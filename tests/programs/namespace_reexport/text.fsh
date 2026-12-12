export namespace Text {
  export function slug(s: string): string {
    return s.toLowerCase().replaceAll(" ", "-");
  }
}
