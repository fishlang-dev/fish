// Problem details for HTTP APIs, as RFC 9457 has them: an error a Router's handler gives or
// throws that answers with an application/problem+json body.

// type is a URI naming the kind of problem, about:blank by default; title its short summary, the
// status's reason phrase by default; detail what went wrong this time; instance a URI naming this
// occurrence. extensions are members of the problem's own, written after the standard ones; one
// naming a standard member is left out, so it can't contradict it.
export type ProblemInit = {
  type?: string;
  title?: string;
  detail?: string;
  instance?: string;
  extensions?: Map<string, Json>;
};

const STANDARD = ["type", "title", "status", "detail", "instance"];

export class Problem extends Error {
  status: i64;
  type: string;
  title: string;
  detail: string | null;
  instance: string | null;
  extensions: Map<string, Json>;

  constructor(status: i64, init?: ProblemInit) {
    super("");
    this.name = "Problem";
    let type = "about:blank";
    let title = Http1.reasonPhrase(status);
    let detail: string | null = null;
    let instance: string | null = null;
    let extensions = new Map<string, Json>();
    if (init !== null) {
      const t = init.type;
      if (t !== null) type = t;
      const given = init.title;
      if (given !== null) title = given;
      detail = init.detail;
      instance = init.instance;
      const more = init.extensions;
      if (more !== null) extensions = more;
    }
    this.message = detail !== null ? detail.clone() : title.clone();
    this.status = status;
    this.type = type;
    this.title = title;
    this.detail = detail;
    this.instance = instance;
    this.extensions = extensions;
  }

  // The problem as its JSON object, the standard members first.
  toJSON(): Map<string, Json> {
    let m = new Map<string, Json>();
    m.set("type", this.type.clone());
    m.set("title", this.title.clone());
    m.set("status", this.status as f64);
    const detail = this.detail;
    if (detail !== null) m.set("detail", detail.clone());
    const instance = this.instance;
    if (instance !== null) m.set("instance", instance.clone());
    for (const [name, value] of this.extensions)
      if (!STANDARD.includes(name)) m.set(name.clone(), value.clone());
    return m;
  }

  intoResponse(): Response {
    let res = new Response(JSON.stringify(this.toJSON()), {
      status: this.status,
    });
    res.headers.set("content-type", "application/problem+json");
    return res;
  }
}
