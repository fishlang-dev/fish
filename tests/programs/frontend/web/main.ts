import { greet } from "./greet.ts";
import kit from "kit";
const shown: string = greet(kit.name);
document.body.textContent = shown;
