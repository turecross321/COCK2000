//! Native USB discovery and `nusb` bulk pipe transport for ACTIA Evolution XS / Lexia-3 VCIs.

use crate::traits::HalError;
use async_trait::async_trait;
use nusb::transfer::{Direction, EndpointType, RequestBuffer};
use serde::{Deserialize, Serialize};
use std::time::Duration;

use super::framing::ActiaBulkTransport;
use super::{ACTIA_PIDS, ACTIA_VID};

/// Default fallback bulk-IN endpoint address if descriptor inspection finds none.
const DEFAULT_EP_IN: u8 = 0x81;
/// Default fallback bulk-OUT endpoint address if descriptor inspection finds none.
const DEFAULT_EP_OUT: u8 = 0x02;

/// Metadata for a discovered ACTIA USB VCI device.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActiaUsbDeviceInfo {
    pub vid: u16,
    pub pid: u16,
    pub product: Option<String>,
    pub serial: Option<String>,
    pub bus: String,
    pub address: u8,
}

/// Map an ACTIA USB PID to the internal `VCommUsb.dll` device type ID used in 3-phase framing.
pub fn device_type_for_pid(pid: u16) -> u8 {
    match pid {
        0xF000 => 0x05,          // PSA XS (1st-gen Lexia-3 / PP2000)
        0xF001 => 0x06,          // CMES USB
        0xF002 => 0x07,          // BBP USB
        0xF007 => 0x08,          // PassThru+ XS
        0xF008 | 0xFF08 => 0x09, // PSA XS Evolution / Test
        _ => 0x09,
    }
}

/// Enumerate all connected ACTIA USB VCIs matching [`ACTIA_VID`] and [`ACTIA_PIDS`].
pub fn discover_actia_devices() -> Vec<ActiaUsbDeviceInfo> {
    let Ok(iter) = nusb::list_devices() else {
        return Vec::new();
    };
    iter.filter(|dev| dev.vendor_id() == ACTIA_VID && ACTIA_PIDS.contains(&dev.product_id()))
        .map(|dev| ActiaUsbDeviceInfo {
            vid: dev.vendor_id(),
            pid: dev.product_id(),
            product: dev.product_string().map(ToOwned::to_owned),
            serial: dev.serial_number().map(ToOwned::to_owned),
            bus: format!("{:03}", dev.bus_number()),
            address: dev.device_address(),
        })
        .collect()
}

/// `nusb`-backed USB bulk transport for ACTIA Evolution XS / Lexia-3 VCIs.
///
/// Works natively without kernel drivers on Linux (`usbfs` + udev), Windows (`WinUSB.sys`),
/// macOS (`IOKit`), and Android (`UsbDeviceConnection` file descriptor via [`Self::from_fd`]).
pub struct NusbBulkTransport {
    interface: nusb::Interface,
    ep_in: u8,
    ep_out: u8,
    dev_type: u8,
    device_info: Option<ActiaUsbDeviceInfo>,
}

impl NusbBulkTransport {
    /// Open the first discovered ACTIA USB VCI device.
    pub fn open_first() -> Result<Self, HalError> {
        let devices = nusb::list_devices()
            .map_err(|e| HalError::Adapter(format!("failed to enumerate USB devices: {}", e)))?;

        let dev_info = devices
            .into_iter()
            .find(|d| d.vendor_id() == ACTIA_VID && ACTIA_PIDS.contains(&d.product_id()))
            .ok_or(HalError::Disconnected)?;

        Self::open_nusb_device_info(dev_info)
    }

    /// Open a specific ACTIA USB VCI matching `target`.
    pub fn open_device(target: &ActiaUsbDeviceInfo) -> Result<Self, HalError> {
        let devices = nusb::list_devices()
            .map_err(|e| HalError::Adapter(format!("failed to enumerate USB devices: {}", e)))?;

        let dev_info = devices
            .into_iter()
            .find(|d| {
                d.vendor_id() == target.vid
                    && d.product_id() == target.pid
                    && format!("{:03}", d.bus_number()) == target.bus
                    && d.device_address() == target.address
            })
            .ok_or(HalError::Disconnected)?;

        Self::open_nusb_device_info(dev_info)
    }

    fn open_nusb_device_info(dev_info: nusb::DeviceInfo) -> Result<Self, HalError> {
        let info = ActiaUsbDeviceInfo {
            vid: dev_info.vendor_id(),
            pid: dev_info.product_id(),
            product: dev_info.product_string().map(ToOwned::to_owned),
            serial: dev_info.serial_number().map(ToOwned::to_owned),
            bus: format!("{:03}", dev_info.bus_number()),
            address: dev_info.device_address(),
        };
        let dev_type = device_type_for_pid(info.pid);
        let device = dev_info
            .open()
            .map_err(|e| HalError::Adapter(format!("failed to open ACTIA USB device: {}", e)))?;

        Self::from_nusb_device(device, dev_type, Some(info))
    }

    /// Wrap an already-opened OS USB file descriptor (e.g. Android `UsbDeviceConnection.getFileDescriptor()`).
    #[cfg(unix)]
    pub fn from_fd(fd: std::os::fd::OwnedFd, pid: u16) -> Result<Self, HalError> {
        let device = nusb::Device::from_fd(fd)
            .map_err(|e| HalError::Adapter(format!("failed to open USB device from fd: {}", e)))?;
        Self::from_nusb_device(device, device_type_for_pid(pid), None)
    }

    fn from_nusb_device(
        device: nusb::Device,
        dev_type: u8,
        device_info: Option<ActiaUsbDeviceInfo>,
    ) -> Result<Self, HalError> {
        let interface = device
            .claim_interface(0)
            .map_err(|e| HalError::Adapter(format!("failed to claim USB interface 0: {}", e)))?;

        let (mut ep_in, mut ep_out) = (None, None);
        for alt in interface.descriptors() {
            for ep in alt.endpoints() {
                if ep.transfer_type() == EndpointType::Bulk {
                    match ep.direction() {
                        Direction::In if ep_in.is_none() => ep_in = Some(ep.address()),
                        Direction::Out if ep_out.is_none() => ep_out = Some(ep.address()),
                        _ => {}
                    }
                }
            }
        }

        Ok(Self {
            interface,
            ep_in: ep_in.unwrap_or(DEFAULT_EP_IN),
            ep_out: ep_out.unwrap_or(DEFAULT_EP_OUT),
            dev_type,
            device_info,
        })
    }

    /// Metadata of the opened USB device, if opened via USB enumeration.
    pub fn device_info(&self) -> Option<&ActiaUsbDeviceInfo> {
        self.device_info.as_ref()
    }
}

#[async_trait]
impl ActiaBulkTransport for NusbBulkTransport {
    async fn bulk_out(&mut self, data: &[u8], timeout: Duration) -> Result<usize, HalError> {
        let fut = self.interface.bulk_out(self.ep_out, data.to_vec());
        let completion = tokio::time::timeout(timeout, fut)
            .await
            .map_err(|_| HalError::Timeout(timeout))?;
        let resp = completion
            .into_result()
            .map_err(|e| HalError::Adapter(format!("USB bulk-OUT error: {}", e)))?;
        Ok(resp.actual_length())
    }

    async fn bulk_in(&mut self, max_len: usize, timeout: Duration) -> Result<Vec<u8>, HalError> {
        let fut = self
            .interface
            .bulk_in(self.ep_in, RequestBuffer::new(max_len));
        let completion = tokio::time::timeout(timeout, fut)
            .await
            .map_err(|_| HalError::Timeout(timeout))?;
        completion
            .into_result()
            .map_err(|e| HalError::Adapter(format!("USB bulk-IN error: {}", e)))
    }

    fn device_type(&self) -> u8 {
        self.dev_type
    }
}
