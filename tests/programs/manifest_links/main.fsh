// A dependency's fish.toml names zlib in `links`, so this program links it with no `--link`.
import { adler } from "checksum";

function main() {
  const text: u8[] = [87, 105, 107, 105, 112, 101, 100, 105, 97];
  console.log(adler(text, 9));
}
// expect: 300286872
