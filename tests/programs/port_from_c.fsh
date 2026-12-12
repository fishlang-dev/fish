// case: port_from_c_library
declare function malloc(a0: u64): MutPtr<u8>;
declare function free(a0: MutPtr<u8>): void;

@c
class counter {}

export function counter_new(): MutPtr<counter> {
  unsafe {
    let c: MutPtr<counter> = (malloc(16) as MutPtr<counter>);
    (((c) as usize + 0) as MutPtr<i64>).write((0 as i64));
    (((c) as usize + 8) as MutPtr<u32>).write((0 as u32));
    return c;
  }
}

export function counter_add(c: MutPtr<counter>, xs: MutPtr<i64>, n: u64): void {
  unsafe {
    for (let i: u64 = (0 as u64); (i < n); i = i.wrappingAdd(1)) {
      (((c) as usize + 0) as MutPtr<i64>).write(((((c) as usize + 0) as MutPtr<i64>).read() + xs.offset(i as i64).read()));
      (((c) as usize + 8) as MutPtr<u32>).write((((c) as usize + 8) as MutPtr<u32>).read().wrappingAdd(1));
    }
  }
}

export function mix(h0: u32, s0: MutPtr<i8>): u32 {
  unsafe {
    let h: u32 = h0;
    let s: MutPtr<i8> = s0;
    while ((s.read()) !== 0) {
      const __t1 = s;
      s = __t1.offset(1);
      h = ((h ^ ((__t1.read() as u8) as u32))).wrappingMul(16777619);
    }
    return h;
  }
}

export function first_positive(a: MutPtr<i32>, n: i32): i32 {
  unsafe {
    let i: i32 = 0;
    while (((i < n) && (a.offset(i as i64).read() <= 0))) {
      i = (i + 1);
    }
    return ((i === n) ? -1 : a.offset(i as i64).read());
  }
}

export function counter_free(c: MutPtr<counter>): void {
  unsafe {
    free((c as MutPtr<u8>));
  }
}

function main() {
  const c = counter_new();
  let xs: FixedArray<i64, 4> = [5, -2, 40, 7];
  counter_add(c, mutPtrOf(xs[0]), 4);
  counter_add(c, mutPtrOf(xs[0]), 2);
  const total = unsafe { (((c) as usize + 0) as MutPtr<i64>).read() };
  const hits = unsafe { (((c) as usize + 8) as MutPtr<u32>).read() };
  console.log(total, hits);
  counter_free(c);
  console.log(mix(2166136261, unsafe { cString("fish") as MutPtr<i8> }), mix(0, unsafe { cString("") as MutPtr<i8> }));
  let a: FixedArray<i32, 5> = [-1, 0, -3, 8, 9];
  let b: FixedArray<i32, 2> = [-1, -2];
  console.log(first_positive(mutPtrOf(a[0]), 5), first_positive(mutPtrOf(b[0]), 2));
}
// expect: 53 6
// expect: 2947385699 0
// expect: 8 -1
