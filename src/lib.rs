//! Portable encoder for the raster stream recovered from the B1 Windows plug-in.

use std::io::{self, Write};

const ROWS_PER_BLOCK: usize = 24;
const END_JOB: [u8; 6] = [0x03, b'e', b'n', b'd', b'\r', b'\n'];

/// Writes a raster payload for one label. Rows are in feed order, MSB first,
/// with black pixels set and any unused bits in the last byte clear.
///
/// The caller controls printer initialization and transport. The output
/// includes the observed job trailer and omits optional driver settings.
pub fn write_raster(
    output: &mut impl Write,
    width_dots: u16,
    height_dots: u16,
    raster: &[u8],
) -> io::Result<()> {
    let row_bytes = usize::from(width_dots).div_ceil(8);
    let height = usize::from(height_dots);
    if row_bytes == 0 || height == 0 || raster.len() != row_bytes * height {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid B1 raster dimensions or length",
        ));
    }

    let unused_bits = (8 - width_dots % 8) % 8;
    let padding_mask = (1_u8 << unused_bits) - 1;
    if raster
        .chunks_exact(row_bytes)
        .any(|row| row[row_bytes - 1] & padding_mask != 0)
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "B1 raster row padding must be zero",
        ));
    }

    let row_width = (row_bytes as u16).to_le_bytes();
    for block in raster.chunks(row_bytes * ROWS_PER_BLOCK) {
        let rows = ((block.len() / row_bytes) as u16).to_le_bytes();
        output.write_all(&[
            0x1d,
            b'v',
            b'0',
            0,
            row_width[0],
            row_width[1],
            rows[0],
            rows[1],
        ])?;
        output.write_all(block)?;
    }
    output.write_all(&END_JOB)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_full_and_partial_blocks() {
        let mut raster = [0; 50];
        raster[0] = 0x80;
        raster[49] = 0x80;
        let mut output = Vec::new();
        write_raster(&mut output, 9, 25, &raster).unwrap();
        assert_eq!(&output[..8], b"\x1dv0\0\x02\0\x18\0");
        assert_eq!(&output[8..56], &raster[..48]);
        assert_eq!(&output[56..64], b"\x1dv0\0\x02\0\x01\0");
        assert_eq!(&output[64..66], &raster[48..]);
        assert_eq!(&output[66..], b"\x03end\r\n");
    }

    #[test]
    fn validates_before_writing() {
        let mut output = Vec::new();
        for (width, height, raster) in [(0, 1, &[][..]), (8, 2, &[0][..]), (9, 1, &[0, 1][..])] {
            assert_eq!(
                write_raster(&mut output, width, height, raster)
                    .unwrap_err()
                    .kind(),
                io::ErrorKind::InvalidInput
            );
            assert!(output.is_empty());
        }
    }
}
