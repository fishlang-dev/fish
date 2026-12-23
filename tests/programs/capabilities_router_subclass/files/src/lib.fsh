class Pages extends Router {
  constructor() {
    super();
  }
}

export function add(): void {
  let pages = new Pages();
  pages["static"]("/", ".", null);
}
