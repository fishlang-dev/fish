// Imports through the aliases fish.toml's [paths] lists, as tsconfig's paths: a `*` stands for the
// rest of the specifier, the first path found of a list is taken, an alias written without a `*`
// matches exactly and wins over one with, a directory means its index.fsh, and a file the aliases
// lead to may use them too.
// expect: postgres://localhost/app
// expect: 2 4
// expect: generated 7
// expect: special
import { url } from "@/lib/db";
import { twice } from "@/util";
import { generated } from "@gen/values";
import { special } from "@/lib/special";

function main() {
  console.log(url());
  console.log(twice(1), twice(2));
  console.log(generated.name, generated.count);
  console.log(special());
}
