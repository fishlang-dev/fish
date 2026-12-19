// For `preload = ["bun-plugin-fish/preload"]` in bunfig.toml: every `.fsh` import goes through fishc.
import { plugin } from "bun";
import { fish } from "./index.ts";

plugin(fish());
