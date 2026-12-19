// std:i18n's catalog is made from the locale files fish.toml names under [i18n]. A package naming
// them is checked by tests/programs/i18n_catalog and tests/unit/i18n.fsh; the repository's own
// fish.toml names none.
// case: i18n_no_source
// error: std:i18n's messages are read from the file fish.toml names under [i18n], and this package names none
import { Messages } from "std:i18n";
function main() {
  console.log(Messages.for("en").title());
}
