# bun-plugin-fish

Import `.fsh` files from a Bun project. Each imported file is compiled by `fishc build --addon`
to a native addon, kept in fishc's cache and rebuilt only when the file, anything it imports, its
package or fishc changed.

```ts
// math.fsh
export function add(a: i64, b: i64): i64 {
  return a + b;
}
```

```ts
// index.ts
import { add } from "./math.fsh";
console.log(add(2, 3));
```

`bunfig.toml` registers the plugin before anything runs:

```toml
preload = ["bun-plugin-fish/preload"]
```

or register it yourself, with options:

```ts
import { plugin } from "bun";
import { fish } from "bun-plugin-fish";
plugin(fish({ release: true }));
```

`fishc` is found on `PATH`, or named by `FISHC` or the `fishc` option. A file's exports cross to
JavaScript as `fishc build --addon` describes; one that can't is an import error naming why.

## Types

Each import writes the file's declarations beside it as `<name>.d.fsh.ts`, where TypeScript looks
for an import of `<name>.fsh`'s once `tsconfig.json` allows it:

```json
{ "compilerOptions": { "allowArbitraryExtensions": true } }
```

An edited `.fsh` file is rebuilt on the next run; Bun keeps a loaded addon for the life of the
process, so `bun --hot` doesn't reload it.
