// case: request_query_typed
// expect: 7 20 hi there true 0.5
// expect: a,b 2 -3
// expect: null null
// req.query<T>() reads each field from the parameter of its name: numbers and booleans parsed,
// repeated keys as arrays, a left-out optional field null.
type Search = { page: i64; limit?: u8; q: string; exact: boolean; ratio: number; tags: string[]; ids: i64[]; sort: string | null };
function main() throws TypeError {
  const req = new Request("http://h/search?page=007&limit=20&q=hi%20there&exact=true&ratio=0.5&tags=a&tags=b&ids=2&ids=-3#top");
  const s = req.query<Search>();
  console.log(s.page, s.limit, s.q, s.exact, s.ratio);
  console.log(s.tags.join(","), s.ids[0], s.ids[1]);
  const t = new Request("http://h/search?page=1&q=&exact=false&ratio=1e3").query<Search>();
  console.log(t.limit, t.sort);
}
// case: request_query_bad_value
// expect: query parameter 'page': expected an integer, got "two"
// expect: query parameter 'on': expected true or false, got "yes"
// expect: query parameter 'ratio': expected a number, got "NaN"
// A value its field's type can't read throws a TypeError naming the parameter.
type Q = { page: i64; on: boolean; ratio: f64 };
function read(url: string) {
  try {
    const q = new Request(url).query<Q>();
    console.log(q.page);
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  read("http://h/?page=two&on=true&ratio=1");
  read("http://h/?page=2&on=yes&ratio=1");
  read("http://h/?page=2&on=true&ratio=NaN");
}
// case: request_query_missing
// expect: query parameter 'page' is missing
// expect: query parameters don't fit: 300 doesn't fit u8 at $.size
// A parameter its field needs is missing, and a number out of its field's range is refused.
type Q = { page: i64; size?: u8 };
function main() {
  try {
    new Request("http://h/?size=1").query<Q>();
  } catch (e) {
    console.log(e.message);
  }
  try {
    new Request("http://h/?page=1&size=300").query<Q>();
  } catch (e) {
    console.log(e.message);
  }
}
// case: request_query_router
// expect: 200 page 3 of [x,y]
// A Router handler reads its query parameters typed.
type Page = { page: i64; tag: string[] };
async function main(): Promise<void> {
  let app = new Router();
  app.get("/items", async (req) => {
    const p = req.query<Page>();
    return new Response(`page ${p.page} of [${p.tag.join(",")}]`);
  });
  const res = await app.handle(new Request("http://h/items?tag=x&page=3&tag=y"));
  console.log(res.status, await res.text());
}
// case: request_query_not_object
// error: 'query<T>()' reads the query string into an object or class type's fields, and 'i64' has none
// The type read has to have fields to read the parameters into.
function main() throws TypeError {
  console.log(new Request("http://h/?a=1").query<i64>());
}
