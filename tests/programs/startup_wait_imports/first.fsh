import { say } from "./say.fsh";

export const first = 1 + (await say(1));
export const [low, high] = [await say(2), first];
