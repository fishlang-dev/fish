// case: urlpattern_pathname
// expect: true false false
// expect: /users/42 { id: '42' } { '0': 'example.com' }
// expect: { path: 'a/b/c' }
// expect: { a: 'x', b: 'y-z' }
// expect: { '0': 'css/app.css' }
// expect: true true false
// expect: true /users/:id *
// A pathname pattern matched against URLs and inits: named segments, a repeated name, a
// wildcard, an optional group, and a URL resolved against a base.
function main(): void throws TypeError {
  const p = new URLPattern({ pathname: "/users/:id" });
  console.log(p.test("https://example.com/users/42"), p.test("https://example.com/users/42/x"), p.test("not a url"));
  const m = p.exec("https://example.com/users/42");
  if (m !== null) console.log(m.pathname.input, m.pathname.groups, m.hostname.groups);
  console.log(new URLPattern({ pathname: "/files/:path+" }).exec({ pathname: "/files/a/b/c" })?.pathname.groups);
  console.log(new URLPattern({ pathname: "/:a-:b" }).exec({ pathname: "/x-y-z" })?.pathname.groups);
  console.log(new URLPattern({ pathname: "/static/*" }).exec({ pathname: "/static/css/app.css" })?.pathname.groups);
  const posts = new URLPattern({ pathname: "/post{s}?/:id" });
  console.log(posts.test({ pathname: "/post/1" }), posts.test({ pathname: "/posts/1" }), posts.test({ pathname: "/postss/1" }));
  console.log(new URLPattern({ pathname: "/a/:x" }).test("../a/1", "https://e.com/b/c"), p.pathname, p.hostname);
}
// case: urlpattern_hostname
// expect: api /books
// expect: false
// expect: true false
// A hostname pattern's segments stop at dots, and an optional name in a pathname takes its slash.
function main(): void throws TypeError {
  const q = new URLPattern({ pathname: "/books/:id?", hostname: ":sub.example.com" });
  const m = q.exec({ pathname: "/books", hostname: "api.example.com" });
  if (m !== null) console.log(m.hostname.groups.sub ?? "none", m.pathname.input);
  console.log(q.test({ pathname: "/books/9", hostname: "example.com" }));
  const r = new URLPattern({ pathname: "/:p*" });
  console.log(r.exec({ pathname: "" }) !== null, r.exec({ pathname: "/" }) !== null);
}
// case: urlpattern_errors
// expect: Invalid URLPattern '/:id/:id': the name 'id' is used twice
// expect: Invalid URLPattern '/(\d+)': regular expression groups are not supported, since Fish has no regex at run time
// expect: Invalid URLPattern '/{a': a '{' has no matching '}'
// A pattern the parser refuses throws a TypeError.
function main() {
  for (const pathname of ["/:id/:id", "/(\\d+)", "/{a"]) {
    try {
      new URLPattern({ pathname });
    } catch (e) {
      console.log(e.message);
    }
  }
}
// case: urlpattern_long_repeat
// expect: true 2000000
// expect: true false
// expect: { p: 'a/b/c' }
// expect: { x: 'a/b', y: 'c' }
// A repeated part matches however many segments an input has, without a call for each.
function main(): void throws TypeError {
  const long = "/a".repeat(1000000);
  const m = new URLPattern({ pathname: "/:p+" }).exec({ pathname: long });
  console.log(m !== null, m !== null ? m.pathname.input.length : 0);
  const b = new URLPattern({ pathname: "/a{/b}*" });
  console.log(b.test({ pathname: "/a" + "/b".repeat(1000) }), b.test({ pathname: "/a" + "/b".repeat(1000) + "/c" }));
  console.log(new URLPattern({ pathname: "/:p+/end" }).exec({ pathname: "/a/b/c/end" })?.pathname.groups);
  console.log(new URLPattern({ pathname: "/:x+/:y" }).exec({ pathname: "/a/b/c" })?.pathname.groups);
}
// case: urlpattern_given_a_url
function main(): void throws TypeError {
  const p = new URLPattern({ pathname: "/a/:id" });
  const found = p.exec(new URL("http://h/a/4?x=1"));
  console.log(found !== null ? found.pathname.groups["id"] : "none");
  console.log(p.test(new URL("http://h/b/4")), p.test({ pathname: "/a/5" }));
}
// expect: 4
// expect: false true
