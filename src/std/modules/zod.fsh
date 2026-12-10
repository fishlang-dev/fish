// Zod's schemas as Fish types, imported as "zod" or std:zod. A file importing `z` has each schema
// lowered while compiling to a `ZodType` of the type it describes (src/zod.fsh), so its checks are
// that type's, refinements included, and parsing is `JSON.parse` of that type.

export class ZodType<T> {
  parse(text: string): T throws JsonError {
    return JSON.parse<T>(text);
  }
}

// `z.infer<typeof S>`: the type schema S reads.
export type ZodInfer<S> = S extends ZodType<infer T> ? T : never;
