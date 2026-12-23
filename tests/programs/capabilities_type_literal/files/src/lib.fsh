class Disk {
  at: i64 = 1;

  read(): i64 {
    return unsafe { 1 };
  }
}

export function one(): i64 {
  const disk: Disk = { at: 2 };
  return disk.read();
}
