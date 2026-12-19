// case: zod_parse
import { z } from "zod";

const Address = z.object({ city: z.string().min(1).max(20) });
const User = z.object({
  name: z.string().min(1).max(8),
  age: z.number().int().min(0).max(150),
  score: z.number(),
  admin: z.boolean(),
  tags: z.array(z.string().max(3)),
  role: z.enum(["owner", "guest"]),
  nick: z.string().optional(),
  manager: z.string().nullable(),
  home: Address,
});
type User = z.infer<typeof User>;

function describe(u: Ref<User>): string {
  return `${u.name} (${u.age}) ${u.role} in ${u.home.city}`;
}

function read(text: string) {
  try {
    const u = User.parse(text);
    console.log(describe(u), u.score, u.admin, u.tags, u.nick ?? "no nick", u.manager ?? "no manager");
  } catch (e) {
    console.log("error:", e.message);
  }
}

function main() {
  read(`{"name": "ann", "age": 30, "score": 1.5, "admin": true, "tags": ["a", "bc"], "role": "owner", "manager": null, "home": {"city": "Oslo"}}`);
  read(`{"name": "bob", "age": 151, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": "ann", "home": {"city": "Rome"}}`);
  read(`{"name": "anastasia", "age": 3, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": null, "home": {"city": "Rome"}}`);
  read(`{"name": "cy", "age": 3, "score": 2, "admin": false, "tags": ["long"], "role": "guest", "manager": null, "home": {"city": "Rome"}}`);
}
// expect: ann (30) owner in Oslo 1.5 true [ 'a', 'bc' ] no nick no manager
// expect: error: expected an integer from 0 to 150 at $.age
// expect: error: expected a string of 1 to 8 characters at $.name
// expect: error: expected a string of at most 3 characters at $.tags[0]
// case: zod_inline_parse
import { z } from "zod";

function main() {
  try {
    const xs = z.array(z.number().int()).parse("[1, 2, 3]");
    let total: i64 = 0;
    for (const x of xs) total += x;
    console.log(total);
  } catch (e) {
    console.log("error:", e.message);
  }
}
// expect: 6
// case: zod_shapes
import { z } from "std:zod";

const Shape = z.union([
  z.object({ kind: z.literal("circle"), radius: z.number() }),
  z.object({ kind: z.literal("square"), side: z.number() }),
]);
const Scores = z.record(z.string(), z.number().int().nonnegative());
const Pair = z.tuple([z.string(), z.boolean()]);
type Shape = z.infer<typeof Shape>;

function area(s: Ref<Shape>): f64 {
  if (s.kind === "circle") return s.radius * s.radius * 3;
  return s.side * s.side;
}

function main() {
  try {
    console.log(area(Shape.parse(`{"kind": "circle", "radius": 2}`)), area(Shape.parse(`{"kind": "square", "side": 3}`)));
    const scores = Scores.parse(`{"ann": 3, "bob": 4}`);
    console.log(scores["bob"]);
    const pair = Pair.parse(`["x", true]`);
    console.log(pair[0], pair[1]);
  } catch (e) {
    console.log("error:", e.message);
  }
}
// expect: 12 9
// expect: 4
// expect: x true
// case: zod_unsupported_constructor
// error: zod's 'z.date' has no Fish type yet
import { z } from "zod";
const When = z.object({ at: z.date() });
function main() {}
// case: zod_unsupported_method
// error: zod's '.email' has no Fish type here
import { z } from "zod";
const Contact = z.object({ email: z.string().email() });
function main() {}
// case: zod_fractional_bound
// error: zod's '.min' takes an integer here
import { z } from "zod";
const Weight = z.number().min(0.5);
function main() {}
// case: zod_exclusive_float_bound
// error: zod's '.positive' on a number that isn't '.int()' has no refinement type
import { z } from "zod";
const Price = z.number().positive();
function main() {}
