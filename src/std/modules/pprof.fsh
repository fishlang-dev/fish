// CPU and heap profiles in pprof's format, served from a running program for `go tool pprof`, as
// Go's net/http/pprof serves them: route them where they should be, as
// `app.get("/debug/pprof/profile", cpuProfile)`. They are off unless FISH_PPROF_TOKEN is set, and
// then answer only a request with "Authorization: Bearer <that token>". The profiles come from a
// build made with `--profile` (CPU) or `--heap-profile`; any other answers 501.
declare function fsh_rt_pprof_heap(length: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_pprof_cpu_mark(): Ptr<u8>;
declare function fsh_rt_pprof_cpu(mark: Ptr<u8>, length: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_pprof_take(profile: Ptr<u8>, out: MutPtr<u8>): void;

// The live and allocated memory sampled so far.
export async function heapProfile(req: Request): Promise<Response> {
  const refused = gate(req);
  if (refused !== null) return refused;
  let length: i64[] = [0];
  const profile = unsafe { fsh_rt_pprof_heap(mutPtrOf(length[0])) };
  if (length[0] < 0)
    return new Response(
      "heap profiles come from a build made with 'fishc build --heap-profile'\n",
      { status: 501 },
    );
  return served(profile, length[0], "heap");
}

// The CPU samples taken over the next ?seconds= seconds, 30 when not given, as Go's does.
export async function cpuProfile(req: Request): Promise<Response> {
  const refused = gate(req);
  if (refused !== null) return refused;
  const given = req.url.match(/[?&]seconds=([^&#]*)/);
  let seconds: i64 = 30;
  if (given !== null) {
    const text = given[1];
    seconds = /^[0-9]{1,4}$/.test(text) ? parseInt(text)! : 0;
  }
  if (seconds < 1 || seconds > 3600)
    return new Response("seconds is a whole number from 1 to 3600\n", {
      status: 400,
    });
  const mark = unsafe { fsh_rt_pprof_cpu_mark() };
  if (unsafe { mark.isNull() })
    return new Response(
      "CPU profiles come from a build made with 'fishc build --profile'\n",
      { status: 501 },
    );
  let gone = false;
  try {
    await sleep(seconds * 1000, req.signal.clone());
  } catch (e) {
    gone = true;
  }
  let length: i64[] = [0];
  const profile = unsafe { fsh_rt_pprof_cpu(mark, mutPtrOf(length[0])) };
  let res = served(profile, length[0], "profile");
  if (gone) res = new Response("", { status: 499 });
  return res;
}

// A request the endpoints don't answer: 404 while FISH_PPROF_TOKEN is unset, as though nothing
// were there, and 401 without its bearer token.
function gate(req: Ref<Request>): Response | null {
  const token = process.env["FISH_PPROF_TOKEN"];
  if (token === null || token.length === 0)
    return new Response("Not Found", { status: 404 });
  const said = req.headers.get("authorization") ?? "";
  if (!same(said, "Bearer " + token)) {
    let res = new Response("Unauthorized\n", { status: 401 });
    res.headers.set("www-authenticate", "Bearer");
    return res;
  }
  return null;
}

// Whether two strings are the same, taking as long whichever byte differs.
function same(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length === y.length ? 0 : 1;
  for (let i: usize = 0; i < x.length && i < y.length; i++)
    diff = diff | ((x[i] ^ y[i]) as i64);
  return diff === 0;
}

function served(profile: Ptr<u8>, length: i64, name: string): Response {
  let bytes: u8[] = new Array(length === 0 ? 1 : length).fill(0 as u8);
  unsafe {
    fsh_rt_pprof_take(profile, mutPtrOf(bytes[0]));
  }
  if (length === 0) bytes = [];
  let res = new Response(bytes);
  res.headers.set("content-type", "application/octet-stream");
  res.headers.set("content-disposition", 'attachment; filename="' + name + '"');
  res.headers.set("cache-control", "no-store");
  return res;
}
