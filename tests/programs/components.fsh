// WebAssembly components' decorators in an ordinary build: `@component.export` leaves its class as
// it was, exported from its file, and `@component.import` lowers its interface to a class of static
// methods calling the component's imports.

// case: components_export_is_a_class
// expect: 5
// expect: true
interface Calc {
  add(a: i32, b: i32): i32;
  isEven(n: u8): boolean;
}

@component.export class CalcImpl implements Calc {
  add(a: i32, b: i32): i32 {
    return a + b;
  }
  isEven(n: u8): boolean {
    return n % 2 === 0;
  }
}

function main() {
  console.log(new CalcImpl().add(2, 3));
  console.log(new CalcImpl().isEven(4));
}

// case: components_import_calls_the_import
// mode: llvm
// ir: fishwit_import_Host_scale
// ir: fishwit_import_Host_echo
@component.import declare interface Host {
  scale(n: i32): i32;
  echo(s: string): string;
}

function main() {
  console.log(Host.scale(2));
  console.log(Host.echo("fish"));
}

// case: components_import_refuses_a_map
@component.import declare interface Host {
  sum(xs: Map<string, i32>): i32;
}

function main() {}
// error: a component can't pass 'Map'; its functions take and give sized numbers, boolean, string, arrays, options, and the records, enums and variants their file declares

// case: components_import_passes_records_lists_and_variants
// mode: llvm
// ir: fishwit_import_Host_scale
// ir: fishwit_import_Host_pick
type Point = { x: i32; label: string };
type Role = "admin" | "user";
enum Shape { Circle(f64), Empty }

@component.import declare interface Host {
  scale(ps: Point[], by: f64): Point | undefined;
  pick(r: Role, s: Shape): Shape throws string;
}

function main() {
  const p = Host.scale([{ x: 1, label: "a" }], 2.0);
  if (p !== undefined) console.log(p.x);
  try {
    const s = Host.pick("admin", Shape.Empty);
    console.log(match (s) {
      case Circle(_) => "circle",
      case Empty => "empty",
    });
  } catch (e) {
    console.log(e);
  }
}

// case: components_import_from_another_package
// mode: llvm
// ir: fishwit_import_Handler_handle
@component.import("wasi:http@0.2.0") declare interface Handler {
  handle(n: i32): i32;
}

function main() {
  console.log(Handler.handle(1));
}

// case: components_import_names_a_package
@component.import("http") declare interface Handler {
  handle(n: i32): i32;
}

function main() {}
// error: '@component.import' takes the WIT package its interface belongs to

// case: components_export_takes_no_package
interface Calc {
  add(a: i32): i32;
}

@component.export("fish:calc") class CalcImpl implements Calc {
  add(a: i32): i32 {
    return a;
  }
}

function main() {}
// error: '@component.export' takes no arguments

// case: components_export_passes_records
// expect: 3 b!
export type Point = { x: i32; label: string };

export interface Calc {
  moved(p: Point): Point;
}

@component.export class CalcImpl implements Calc {
  moved(p: Point): Point {
    return { x: p.x + 2, label: `${p.label}!` };
  }
}

function main() {
  const p = new CalcImpl().moved({ x: 1, label: "b" });
  console.log(p.x, p.label);
}

// case: components_import_refuses_a_field
@component.import declare interface Host {
  scale: (n: i32) => i32;
}

function main() {}
// error: a component interface's members are methods with their types written

// case: components_export_marks_a_class
@component.export function add(a: i32, b: i32): i32 {
  return a + b;
}

function main() {}
// error: '@component.export' marks a class implementing the interfaces a component exports

// case: components_import_marks_an_interface
@component.import class Host {}

function main() {}
// error: '@component.import' marks an interface
