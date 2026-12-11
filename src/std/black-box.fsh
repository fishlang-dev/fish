declare function fsh_rt_black_box(at: Ptr<u8>): void;
// Gives back `value` unchanged, hiding from the optimizer what it is and that it is used, so a
// benchmark measures the work producing or consuming it rather than nothing, as Rust's
// std::hint::black_box does. `__blackBoxAddress` lends it at its address for the opaque call.
function blackBox<T>(value: T): T {
  unsafe {
    fsh_rt_black_box(__blackBoxAddress(value));
  }
  return value;
}
