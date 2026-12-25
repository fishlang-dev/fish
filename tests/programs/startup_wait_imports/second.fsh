import { say } from "./say.fsh";
import { first } from "./first.fsh";

export const second = [first, await say(3)];
console.log("second made");
