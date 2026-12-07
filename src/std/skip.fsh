
declare function fsh_rt_exit(code: i64): void;
// Ends the test calling it as skipped, saying why: 'fishc test' reports it as 'skip', apart from
// passed and failed. The process exits with 77, the status Automake's test drivers read as a skip.
function skip(reason: string): never {
  console.log("skip: " + reason);
  unsafe { fsh_rt_exit(77) };
  // The C call never returns.
  while (true) {}
}
