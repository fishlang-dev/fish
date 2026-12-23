interface Read {
  static read(): i64;
}

class Disk {
  static read(): i64 {
    return unsafe { 1 };
  }
}

function run<T extends Read>(): i64 {
  return T.read();
}

export function one(): i64 {
  return run<Disk>();
}
