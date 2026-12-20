//! Flutter / C-ABI FFI bridge for `pp2000-core`.
//!
//! Exposes:
//! - [`api`]: clean `flutter_rust_bridge`-ready Rust API functions.
//! - [`pp2000_ffi_call_json`] + [`pp2000_ffi_free_string`]: zero-codegen C-ABI JSON entrypoint
//!   callable directly from Dart (`dart:ffi`), Python (`ctypes`), or C/C++.

pub mod api;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::catch_unwind;

#[derive(Serialize)]
struct FfiEnvelope {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

/// Invoke a `pp2000-ffi` API method via C-ABI JSON dispatch.
///
/// Always returns a heap-allocated NUL-terminated UTF-8 JSON string of the form:
/// - `{"ok":true,"data":...}` on success
/// - `{"ok":false,"error":"..."}` on failure
///
/// The caller **must** free the returned pointer with [`pp2000_ffi_free_string`].
///
/// # Safety
/// - `method` must be a valid NUL-terminated UTF-8 C string.
/// - `args_json` may be null (treated as `"{}"`) or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn pp2000_ffi_call_json(
    method: *const c_char,
    args_json: *const c_char,
) -> *mut c_char {
    let result = catch_unwind(|| {
        if method.is_null() {
            return Err("method pointer is null".to_string());
        }
        let method_str = CStr::from_ptr(method)
            .to_str()
            .map_err(|e| format!("method is not valid UTF-8: {e}"))?;

        let args_str = if args_json.is_null() {
            "{}"
        } else {
            CStr::from_ptr(args_json)
                .to_str()
                .map_err(|e| format!("args_json is not valid UTF-8: {e}"))?
        };

        dispatch_json(method_str, args_str)
    });

    let envelope = match result {
        Ok(Ok(data)) => FfiEnvelope {
            ok: true,
            data: Some(data),
            error: None,
        },
        Ok(Err(err)) => FfiEnvelope {
            ok: false,
            data: None,
            error: Some(err),
        },
        Err(_) => FfiEnvelope {
            ok: false,
            data: None,
            error: Some("internal panic inside pp2000_ffi_call_json".to_string()),
        },
    };

    let serialized = serde_json::to_string(&envelope)
        .unwrap_or_else(|_| r#"{"ok":false,"error":"failed to serialize FFI response"}"#.into());
    CString::new(serialized)
        .unwrap_or_else(|_| {
            CString::new(r#"{"ok":false,"error":"FFI response contained NUL byte"}"#)
                .expect("static fallback has no NUL")
        })
        .into_raw()
}

/// Free a string previously returned by [`pp2000_ffi_call_json`].
///
/// # Safety
/// `ptr` must either be null or a pointer returned by [`pp2000_ffi_call_json`] that has not
/// already been freed.
#[no_mangle]
pub unsafe extern "C" fn pp2000_ffi_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        let _ = CString::from_raw(ptr);
    }
}

fn dispatch_json(method: &str, args_json: &str) -> Result<Value, String> {
    let args: Value = if args_json.trim().is_empty() {
        Value::Object(serde_json::Map::new())
    } else {
        serde_json::from_str(args_json).map_err(|e| format!("invalid args_json: {e}"))?
    };

    match method {
        "discover_adapters" => to_val(api::discover_adapters()),
        "connect_adapter" => {
            #[derive(Deserialize)]
            struct Args {
                uri: String,
            }
            let a: Args = parse_args(args)?;
            to_val(api::connect_adapter(a.uri)?)
        }
        "disconnect_adapter" => {
            api::disconnect_adapter()?;
            Ok(Value::Null)
        }
        "connection_status" => to_val(api::connection_status()?),
        "read_vin" => to_val(api::read_vin()?),
        "decode_dam_code" => {
            #[derive(Deserialize)]
            struct Args {
                input: String,
            }
            let a: Args = parse_args(args)?;
            to_val(api::decode_dam_code(a.input)?)
        }
        "run_global_test_json" => {
            let bus_mode = args
                .get("bus_mode")
                .and_then(Value::as_str)
                .map(|s| s.to_string());
            parse_json_str(&api::run_global_test_with_mode_json(bus_mode)?)
        }
        "probe_single_ecu_json" => {
            #[derive(Deserialize)]
            struct Args {
                ecu_id: String,
            }
            let a: Args = parse_args(args)?;
            parse_json_str(&api::probe_single_ecu_json(a.ecu_id)?)
        }
        "read_dtcs_json" => {
            #[derive(Deserialize)]
            struct Args {
                ecu_id: String,
            }
            let a: Args = parse_args(args)?;
            parse_json_str(&api::read_dtcs_json(a.ecu_id)?)
        }
        "clear_dtcs" => {
            #[derive(Deserialize)]
            struct Args {
                ecu_id: String,
            }
            let a: Args = parse_args(args)?;
            api::clear_dtcs(a.ecu_id)?;
            Ok(Value::Null)
        }
        "correlate_dtcs_json" => {
            let input_str = if let Some(s) = args.get("global_test_json").and_then(Value::as_str) {
                s.to_string()
            } else {
                serde_json::to_string(&args).map_err(|e| e.to_string())?
            };
            parse_json_str(&api::correlate_dtcs_json(input_str)?)
        }
        "read_live_pids_json" => {
            let ecu_id = args
                .get("ecu_id")
                .and_then(Value::as_str)
                .map(|s| s.to_string());
            let bus_mode = args
                .get("bus_mode")
                .and_then(Value::as_str)
                .map(|s| s.to_string());
            parse_json_str(&api::read_live_pids_json(ecu_id, bus_mode)?)
        }
        "send_raw_uds_hex" => {
            #[derive(Deserialize)]
            struct Args {
                ecu_id: Option<String>,
                hex_payload: String,
            }
            let a: Args = parse_args(args)?;
            to_val(api::send_raw_uds_hex(a.ecu_id, a.hex_payload)?)
        }
        "get_bus_log_json" => {
            #[derive(Deserialize)]
            struct Args {
                limit: Option<usize>,
            }
            let a: Args = parse_args(args)?;
            parse_json_str(&api::get_bus_log_json(a.limit)?)
        }
        "garage_init" => {
            #[derive(Deserialize)]
            struct Args {
                db_path: Option<String>,
            }
            let a: Args = parse_args(args)?;
            api::garage_init(a.db_path)?;
            Ok(Value::Null)
        }
        "garage_upsert_vehicle_json" => {
            let v_str = serde_json::to_string(&args).map_err(|e| e.to_string())?;
            api::garage_upsert_vehicle_json(v_str)?;
            Ok(Value::Null)
        }
        "garage_list_vehicles" => to_val(api::garage_list_vehicles()?),
        "garage_record_scan_json" => {
            #[derive(Deserialize)]
            struct Args {
                vin: String,
                mileage_km: Option<u32>,
                battery_voltage: Option<f32>,
                results: Value,
            }
            let a: Args = parse_args(args)?;
            let results_str = serde_json::to_string(&a.results).map_err(|e| e.to_string())?;
            parse_json_str(&api::garage_record_scan_json(
                a.vin,
                a.mileage_km,
                a.battery_voltage,
                results_str,
            )?)
        }
        "garage_list_scans_json" => {
            #[derive(Deserialize)]
            struct Args {
                vin: String,
            }
            let a: Args = parse_args(args)?;
            parse_json_str(&api::garage_list_scans_json(a.vin)?)
        }
        "telecoding_create_snapshot_json" => {
            let req_str = serde_json::to_string(&args).map_err(|e| e.to_string())?;
            parse_json_str(&api::telecoding_create_snapshot_json(req_str)?)
        }
        "telecoding_diff_snapshots_json" => {
            #[derive(Deserialize)]
            struct Args {
                before: Value,
                after: Value,
            }
            let a: Args = parse_args(args)?;
            let before_str = serde_json::to_string(&a.before).map_err(|e| e.to_string())?;
            let after_str = serde_json::to_string(&a.after).map_err(|e| e.to_string())?;
            parse_json_str(&api::telecoding_diff_snapshots_json(before_str, after_str)?)
        }
        other => Err(format!("unknown FFI method '{other}'")),
    }
}

fn parse_args<T: for<'de> Deserialize<'de>>(args: Value) -> Result<T, String> {
    serde_json::from_value(args).map_err(|e| format!("invalid arguments: {e}"))
}

fn to_val<T: Serialize>(v: T) -> Result<Value, String> {
    serde_json::to_value(v).map_err(|e| e.to_string())
}

fn parse_json_str(s: &str) -> Result<Value, String> {
    serde_json::from_str(s).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call_c_abi(method: &str, args_json: &str) -> Value {
        let c_method = CString::new(method).unwrap();
        let c_args = CString::new(args_json).unwrap();
        let raw_ptr = unsafe { pp2000_ffi_call_json(c_method.as_ptr(), c_args.as_ptr()) };
        assert!(!raw_ptr.is_null());
        let resp_str = unsafe { CStr::from_ptr(raw_ptr) }.to_str().unwrap().to_string();
        unsafe { pp2000_ffi_free_string(raw_ptr) };
        serde_json::from_str(&resp_str).unwrap()
    }

    #[test]
    fn c_abi_end_to_end_workflow() {
        // 1. Decode DAM code
        let dam = call_c_abi("decode_dam_code", r#"{"input":"1132089"}"#);
        assert_eq!(dam["ok"], true);
        assert_eq!(dam["data"]["manufacture_date"], "2007-11-06");
        assert_eq!(dam["data"]["factory_name"], "Sochaux");

        // 2. Discover adapters
        let disc = call_c_abi("discover_adapters", "{}");
        assert_eq!(disc["ok"], true);
        assert!(disc["data"]
            .as_array()
            .unwrap()
            .iter()
            .any(|a| a["uri"] == "mock"));

        // 3. Connect to mock vehicle
        let conn = call_c_abi("connect_adapter", r#"{"uri":"mock"}"#);
        assert_eq!(conn["ok"], true);
        assert_eq!(conn["data"]["supports_hs_can"], true);

        // 4. Run Global Test & verify correlated report
        let gt = call_c_abi("run_global_test_json", "{}");
        assert_eq!(gt["ok"], true);
        assert_eq!(gt["data"]["report"]["total_dtcs"], 2);

        // 5. Raw UDS hex pass-through
        let raw = call_c_abi(
            "send_raw_uds_hex",
            r#"{"ecu_id":"ECM_UDS","hex_payload":"22 F1 90"}"#,
        );
        assert_eq!(raw["ok"], true);
        assert!(raw["data"]["response_hex"]
            .as_str()
            .unwrap()
            .starts_with("62F190"));

        // 6. My Garage upsert & list
        let init = call_c_abi("garage_init", "{}");
        assert_eq!(init["ok"], true);
        let upsert = call_c_abi(
            "garage_upsert_vehicle_json",
            r#"{"vin":"VF34C5FW09S123456","make":"Peugeot","model":"308 T7","project":"T7","dam":"1132089","image_path":null,"mileage_km":120000}"#,
        );
        assert_eq!(upsert["ok"], true);
        let list = call_c_abi("garage_list_vehicles", "{}");
        assert_eq!(list["ok"], true);
        assert_eq!(list["data"].as_array().unwrap().len(), 1);

        // 7. Unknown method returns structured error without panicking
        let bad = call_c_abi("nonexistent_method", "{}");
        assert_eq!(bad["ok"], false);
        assert!(bad["error"].as_str().unwrap().contains("unknown FFI method"));

        // 8. Telecoding snapshot & diff via C-ABI
        let snap1 = call_c_abi(
            "telecoding_create_snapshot_json",
            r#"{"vin":"VF34C5FW09S123456","ecu_id":"BSI","zones":{"C0":"010203"},"parameters":{"DRL":"Off"},"label":"Before"}"#,
        );
        assert_eq!(snap1["ok"], true);
        let snap2 = call_c_abi(
            "telecoding_create_snapshot_json",
            r#"{"vin":"VF34C5FW09S123456","ecu_id":"BSI","zones":{"C0":"01FF03"},"parameters":{"DRL":"On"},"label":"After"}"#,
        );
        assert_eq!(snap2["ok"], true);
        let diff_args = serde_json::json!({
            "before": snap1["data"],
            "after": snap2["data"],
        });
        let diff = call_c_abi("telecoding_diff_snapshots_json", &diff_args.to_string());
        assert_eq!(diff["ok"], true);
        assert_eq!(diff["data"]["has_changes"], true);
        assert_eq!(diff["data"]["zone_diffs"].as_array().unwrap().len(), 1);
        assert_eq!(diff["data"]["parameter_diffs"].as_array().unwrap().len(), 1);

        // 9. Record scan in My Garage & list scans
        let rec_args = serde_json::json!({
            "vin": "VF34C5FW09S123456",
            "mileage_km": 120500,
            "battery_voltage": 12.6,
            "results": gt["data"]["results"],
        });
        let rec = call_c_abi("garage_record_scan_json", &rec_args.to_string());
        assert_eq!(rec["ok"], true);
        assert_eq!(rec["data"]["total_dtcs"], 2);
        let scans = call_c_abi(
            "garage_list_scans_json",
            r#"{"vin":"VF34C5FW09S123456"}"#,
        );
        assert_eq!(scans["ok"], true);
        assert_eq!(scans["data"].as_array().unwrap().len(), 1);

        // 10. Correlate DTCs directly from Global Test results JSON
        let corr = call_c_abi(
            "correlate_dtcs_json",
            &serde_json::to_string(&gt["data"]["results"]).unwrap(),
        );
        assert_eq!(corr["ok"], true);
        assert_eq!(corr["data"]["total_dtcs"], 2);

        // 11. Null safety
        let null_resp_ptr = unsafe { pp2000_ffi_call_json(std::ptr::null(), std::ptr::null()) };
        let null_str = unsafe { CStr::from_ptr(null_resp_ptr) }
            .to_str()
            .unwrap()
            .to_string();
        unsafe { pp2000_ffi_free_string(null_resp_ptr) };
        let null_val: Value = serde_json::from_str(&null_str).unwrap();
        assert_eq!(null_val["ok"], false);
    }
}
