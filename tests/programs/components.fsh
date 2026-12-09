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
// ir: @fishwit_import_Host_scale(
// ir: @fishwit_import_Host_echo_result(
@component.import declare interface Host {
  scale(n: i32): i32;
  echo(s: string): string;
}

function main() {
  console.log(Host.scale(2));
  console.log(Host.echo("fish"));
}

// case: components_import_refuses_an_array
@component.import declare interface Host {
  sum(xs: i32[]): i32;
}

function main() {}
// error: a component can't pass this type yet; its functions take and give sized numbers, boolean and string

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
