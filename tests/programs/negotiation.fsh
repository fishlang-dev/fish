// case: negotiation_accepts
// expect: application/json
// expect: html
// expect: json
// expect: text/html
// expect: null
// expect: image/png
// expect: json
// expect: null
// req.accepts picks the offer the Accept header gives the highest q, the more specific range
// deciding an offer's q and breaking ties, and the first offer winning with no header.
function asked(accept: string | null): Request {
  let req = new Request("http://localhost/");
  if (accept !== null) req.headers.set("accept", accept);
  return req;
}

function main() {
  console.log(asked("application/json").accepts(["text/html", "application/json"]));
  console.log(asked("text/html, application/json;q=0.9").accepts(["json", "html"]));
  console.log(asked("text/*;q=0.5, application/json").accepts(["html", "json"]));
  console.log(asked("text/*, text/plain;q=0.2").accepts(["text/plain", "text/html"]));
  console.log(asked("application/json;q=0, text/plain").accepts(["json", "html"]));
  console.log(asked("image/*;q=0.8, */*;q=0.1").accepts(["text/html", "image/png"]));
  console.log(asked(null).accepts(["json", "html"]));
  console.log(asked("text/html").accepts(["nonsense"]));
}
// case: negotiation_languages
// expect: fr
// expect: en-US
// expect: en
// expect: de
// expect: null
// expect: en
// req.acceptsLanguages picks by q the same way, a range naming its tag's prefix matching it, as
// en does en-US.
function asked(accept: string | null): Request {
  let req = new Request("http://localhost/");
  if (accept !== null) req.headers.set("accept-language", accept);
  return req;
}

function main() {
  console.log(asked("fr-CH, fr;q=0.9, en;q=0.8").acceptsLanguages(["en", "fr"]));
  console.log(asked("en").acceptsLanguages(["de", "en-US"]));
  console.log(asked("en-GB, de;q=0.5").acceptsLanguages(["de", "en"]));
  console.log(asked("*;q=0.5, en;q=0").acceptsLanguages(["en", "de"]));
  console.log(asked("fr").acceptsLanguages(["en", "de"]));
  console.log(asked(null).acceptsLanguages(["en", "fr"]));
}
