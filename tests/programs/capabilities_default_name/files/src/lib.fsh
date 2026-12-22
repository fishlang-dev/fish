export default function read(): i64 {
  return unsafe { 1 };
}

export function one(): i64 {
  return read();
}
