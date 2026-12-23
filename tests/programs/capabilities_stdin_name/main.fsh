// Standard input's file can't be turned to another path.
// error: cannot assign to 'name' because it is a read-only property
import { one } from "files";

function main(): void {
  one();
}
