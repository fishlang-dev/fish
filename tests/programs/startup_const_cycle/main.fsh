// A file the entry imports runs first, so its read of the entry's const comes before the entry makes it.
// error: 'userName' is read here before the start-up code makes it
import { shown } from "./a.fsh";
export const userName: string = (process.env.USER_NAME ?? "none").trim();
function main() {
  console.log(shown);
}
