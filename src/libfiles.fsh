// The build files `fishc build --lib` writes beside a library and its header, so C and C++ builds
// find it with pkg-config or CMake. Both name the folder they sit in rather than a fixed path, so
// the folder can be moved whole. `libs` is what a static library needs linked after it; a shared
// one already carries that.

export function pkgConfig(
  name: string,
  version: string,
  kind: "static" | "shared",
  libs: Ref<string[]>,
): string {
  const needs =
    kind === "static" && libs.length > 0 ? ` ${libs.join(" ")}` : "";
  return [
    "prefix=${pcfiledir}",
    "libdir=${prefix}",
    "includedir=${prefix}",
    "",
    `Name: ${name}`,
    `Description: the Fish library ${name}, built by fishc`,
    `Version: ${version}`,
    "Cflags: -I${includedir}",
    `Libs: -L\${libdir} -l${name}${needs}`,
    "",
  ].join("\n");
}

// `file` is the library's file name, as written beside this file.
export function cmakeConfig(
  name: string,
  kind: "static" | "shared",
  file: string,
  libs: Ref<string[]>,
): string {
  const target = `${name}::${name}`;
  let lines = [
    `# The Fish library ${name}, built by fishc: find_package(${name} CONFIG PATHS <this folder>), then link ${target}.`,
    `if(NOT TARGET ${target})`,
    `  add_library(${target} ${kind === "static" ? "STATIC" : "SHARED"} IMPORTED)`,
    `  set_target_properties(${target} PROPERTIES`,
    `    IMPORTED_LOCATION "\${CMAKE_CURRENT_LIST_DIR}/${file}"`,
    `    INTERFACE_INCLUDE_DIRECTORIES "\${CMAKE_CURRENT_LIST_DIR}"`,
  ];
  if (kind === "static" && libs.length > 0)
    lines.push(`    INTERFACE_LINK_LIBRARIES "${libs.join(";")}"`);
  for (const l of ["  )", "endif()", ""]) lines.push(l);
  return lines.join("\n");
}
