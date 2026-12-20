//! `Decode32.DLL` (`@Decodage`) stream decoder/encoder and `LIGNE*.COD` LCD line decoder.
//!
//! Used by PP2000 / Lexia for `/APP/OUTILREP/MDTEP/*.s` SGML scripts and
//! `/APP/OUTILREP/Dicortep/<LANG>/LIGNE*.COD` 20-byte fixed-width ELIT/TEP LCD dictionaries.

/// Reversed `Decode32.DLL` (`@Decodage`) backward byte-chain inverse.
///
/// Byte 0 is left unmodified (e.g., `0x3C` `'<'` in SGML files).
/// For `i = (len - 1)..=1`:
/// `b[i] = b[i].wrapping_sub(b[i - 1]).wrapping_sub(((i * 5 + 13) & 0xFF) as u8)`
pub fn decode32(input: &[u8]) -> Vec<u8> {
    let mut buf = input.to_vec();
    if buf.len() <= 1 {
        return buf;
    }
    for i in (1..buf.len()).rev() {
        let key = ((i.wrapping_mul(5).wrapping_add(13)) & 0xFF) as u8;
        buf[i] = buf[i].wrapping_sub(buf[i - 1]).wrapping_sub(key);
    }
    buf
}

/// Forward encoder matching [`decode32`] (for round-trip testing and authoring).
///
/// Byte 0 is left unmodified.
/// For `i = 1..len`:
/// `b[i] = b[i].wrapping_add(b[i - 1]).wrapping_add(((i * 5 + 13) & 0xFF) as u8)`
pub fn encode32(plain: &[u8]) -> Vec<u8> {
    let mut buf = plain.to_vec();
    if buf.len() <= 1 {
        return buf;
    }
    for i in 1..buf.len() {
        let key = ((i.wrapping_mul(5).wrapping_add(13)) & 0xFF) as u8;
        buf[i] = buf[i].wrapping_add(buf[i - 1]).wrapping_add(key);
    }
    buf
}

/// Decodes a `Dicortep/<LANG>/LIGNE*.COD` file into 20-character ELIT/TEP LCD lines.
///
/// Applies [`decode32`], splits into fixed 20-byte records, and decodes each record
/// from OEM CP850 to UTF-8.
pub fn decode_ligne_cod(input: &[u8]) -> Vec<String> {
    let decoded = decode32(input);
    decoded
        .chunks(20)
        .map(|chunk| decode_cp850(chunk))
        .collect()
}

/// Decodes a CP850 byte slice to a UTF-8 `String` (stopping at any embedded NUL byte).
pub fn decode_cp850(bytes: &[u8]) -> String {
    let slice = match bytes.iter().position(|&b| b == 0) {
        Some(pos) => &bytes[..pos],
        None => bytes,
    };
    let mut out = String::with_capacity(slice.len());
    for &b in slice {
        if b < 0x80 {
            out.push(b as char);
        } else {
            out.push(CP850_HIGH[(b - 0x80) as usize]);
        }
    }
    out
}

/// Standard IBM Code Page 850 high-half mapping (`0x80..=0xFF`).
#[rustfmt::skip]
const CP850_HIGH: [char; 128] = [
    '\u{00C7}', '\u{00FC}', '\u{00E9}', '\u{00E2}', '\u{00E4}', '\u{00E0}', '\u{00E5}', '\u{00E7}',
    '\u{00EA}', '\u{00EB}', '\u{00E8}', '\u{00EF}', '\u{00EE}', '\u{00EC}', '\u{00C4}', '\u{00C5}',
    '\u{00C9}', '\u{00E6}', '\u{00C6}', '\u{00F4}', '\u{00F6}', '\u{00F2}', '\u{00FB}', '\u{00F9}',
    '\u{00FF}', '\u{00D6}', '\u{00DC}', '\u{00F8}', '\u{00A3}', '\u{00D8}', '\u{00D7}', '\u{0192}',
    '\u{00E1}', '\u{00ED}', '\u{00F3}', '\u{00FA}', '\u{00F1}', '\u{00D1}', '\u{00AA}', '\u{00BA}',
    '\u{00BF}', '\u{00AE}', '\u{00AC}', '\u{00BD}', '\u{00BC}', '\u{00A1}', '\u{00AB}', '\u{00BB}',
    '\u{2591}', '\u{2592}', '\u{2593}', '\u{2502}', '\u{2524}', '\u{00C1}', '\u{00C2}', '\u{00C0}',
    '\u{00A9}', '\u{2563}', '\u{2551}', '\u{2557}', '\u{255D}', '\u{00A2}', '\u{00A5}', '\u{2510}',
    '\u{2514}', '\u{2534}', '\u{252C}', '\u{251C}', '\u{2500}', '\u{253C}', '\u{00E3}', '\u{00C3}',
    '\u{255A}', '\u{2554}', '\u{2569}', '\u{2566}', '\u{2560}', '\u{2550}', '\u{256C}', '\u{00A4}',
    '\u{00F0}', '\u{00D0}', '\u{00CA}', '\u{00CB}', '\u{00C8}', '\u{0131}', '\u{00CD}', '\u{00CE}',
    '\u{00CF}', '\u{2518}', '\u{250C}', '\u{2588}', '\u{2584}', '\u{00A6}', '\u{00CC}', '\u{2580}',
    '\u{00D3}', '\u{00DF}', '\u{00D4}', '\u{00D2}', '\u{00F5}', '\u{00D5}', '\u{00B5}', '\u{00FE}',
    '\u{00DE}', '\u{00DA}', '\u{00DB}', '\u{00D9}', '\u{00FD}', '\u{00DD}', '\u{00AF}', '\u{00B4}',
    '\u{00AD}', '\u{00B1}', '\u{2017}', '\u{00BE}', '\u{00B6}', '\u{00A7}', '\u{00F7}', '\u{00B8}',
    '\u{00B0}', '\u{00A8}', '\u{00B7}', '\u{00B9}', '\u{00B3}', '\u{00B2}', '\u{25A0}', '\u{00A0}',
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_sgml_stream() {
        let sgml = b"<arbdiag nomfich=97>\r\n<tarb><textlibr>MENU TEP MM8P</textlibr></tarb>\r\n</arbdiag>";
        let encoded = encode32(sgml);
        assert_eq!(encoded[0], b'<');
        assert_ne!(&encoded[1..], &sgml[1..]);
        let decoded = decode32(&encoded);
        assert_eq!(decoded, sgml);
    }

    #[test]
    fn round_trip_edge_cases() {
        assert_eq!(decode32(&[]), Vec::<u8>::new());
        assert_eq!(decode32(&[0x3C]), vec![0x3C]);

        let all_bytes: Vec<u8> = (0..=255).collect();
        let encoded = encode32(&all_bytes);
        assert_eq!(decode32(&encoded), all_bytes);
    }

    #[test]
    fn decode_ligne_cod_20_byte_records() {
        let mut plain = Vec::new();
        plain.extend_from_slice(b"-=   AUTOMOBILE   =-");
        plain.extend_from_slice(b"    ACTIA France    ");
        // Include a CP850 accented character: 0x82 = 'é', 0xF8 = '°'
        let line3 = *b"Temp\x82rature 90\xF8C    ";
        assert_eq!(line3.len(), 20);
        plain.extend_from_slice(&line3);

        let encoded = encode32(&plain);
        let lines = decode_ligne_cod(&encoded);
        assert_eq!(
            lines,
            vec![
                "-=   AUTOMOBILE   =-",
                "    ACTIA France    ",
                "Température 90°C    ",
            ]
        );
    }
}
