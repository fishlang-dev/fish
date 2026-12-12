// std:image's runtime half: where its codec libraries are looked for, and which units a program
// calling it gets.
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { callsImage, runtimeUnits } from "../../src/main.fsh";
import { findImageCodecs, type Target } from "../../src/target.fsh";
import { removed, same, scratch } from "./support.fsh";

function musl(compile: string[]): Target {
  return {
    triple: "x86_64-unknown-linux-musl",
    compile,
    link: [],
    ar: "llvm-ar",
  };
}

test("image codecs for another target are looked for only in its sysroot", () => {
  const tmp = scratch("fish-image-");
  const sysroot = join(tmp, "sysroot");
  const none = findImageCodecs(musl(["-target", "x86_64-unknown-linux-musl"]));
  assert(
    "missing" in none &&
      none.missing.includes(
        "needs libjpeg-turbo, libpng and libwebp built for x86_64-unknown-linux-musl, and no sysroot was given",
      ),
    "found with no sysroot",
  );
  try {
    mkdirSync(join(sysroot, "usr", "include", "webp"), { recursive: true });
    writeFileSync(join(sysroot, "usr", "include", "turbojpeg.h"), "");
    writeFileSync(join(sysroot, "usr", "include", "png.h"), "");
  } catch (e) {
    assert(false, e.message);
  }
  const partial = findImageCodecs(
    musl(["-target", "x86_64-unknown-linux-musl", "--sysroot", sysroot]),
  );
  assert("missing" in partial, "found without webp's header");
  try {
    writeFileSync(join(sysroot, "usr", "include", "webp", "encode.h"), "");
  } catch (e) {
    assert(false, e.message);
  }
  const found = findImageCodecs(
    musl(["-target", "x86_64-unknown-linux-musl", "--sysroot", sysroot]),
  );
  assert("link" in found, "found with every header in the sysroot");
  if ("link" in found)
    same(
      JSON.stringify(found.link),
      `["-lturbojpeg","-lpng16","-lwebp"]`,
      "the libraries linked",
    );
  removed(tmp);
});

test("only a program calling std:image's runtime gets its unit", () => {
  const ir = `  %r = call ptr @"fsh_rt_image_decode"(ptr %p, i64 3, i64 10, ptr %q)`;
  assert(callsImage([ir]), "a call of the decoder");
  assert(
    !callsImage([`declare ptr @"fsh_rt_image_decode"(ptr, i64, i64, ptr)`]),
    "a declaration alone",
  );
  try {
    const names = runtimeUnits([ir], false).map((u) => u.name);
    assert(
      names.includes("image") || names.includes("image-missing"),
      `units: ${names.join(", ")}`,
    );
    assert(
      !runtimeUnits([""], false).some((u) => u.name.startsWith("image")),
      "a program not calling it",
    );
  } catch (e) {
    assert(false, e.message);
  }
});
