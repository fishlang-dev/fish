// A typed message catalog from the locale files fish.toml names under [i18n]: a method per key,
// plural, selectordinal and select arms chosen by each locale's CLDR rules, `#` as the plural's
// number less its offset, ICU's apostrophe quoting, a key a translation lacks shown from the
// source, and locales falling back by subtags and then to the source.
// warning: 'locales/fr.json' has no message 'party', so the one in 'locales/en.json' is shown
// warning: 'locales/fr.json' has no message 'pronoun', so the one in 'locales/en.json' is shown
// warning: 'locales/fr.json' has no message 'total', so the one in 'locales/en.json' is shown
// expect: Your cart is empty | 0 article | 0 товаров | 0 item
// expect: 1 item | 1 article | 1 товар | 1 item
// expect: 2 items | 2 articles | 2 товара | 2 itens
// expect: 5 items | 5 articles | 5 товаров | 5 itens
// expect: 21 товар 1.5 товара
// expect: Hello, Ada! Prices are in {braces} and it's fine.
// expect: Bonjour, Ada !
// expect: Ann invites nobody
// expect: Ann invites Bob
// expect: Ann invites Bob and 1 other
// expect: Ann invites Bob and 2 others
// expect: Ann invites Bob and 2 others
// expect: She replied | They replied | Ela respondeu
// expect: You finished 1st | 1er
// expect: You finished 2nd | 2e
// expect: You finished 3rd | 3e
// expect: You finished 4th | 4e
// expect: You finished 11th | 11e
// expect: You finished 22nd | 22e
// expect: Total: 1250 | Итого: 3.5
// expect: Welcome en | Bienvenue fr | Bem-vindo pt-BR | Добро пожаловать ru
// expect: Bem-vindo | en | en
import { Messages } from "std:i18n";

function main() {
  const en = Messages.for("en-US");
  const fr = Messages.for("fr_CA");
  const ru = Messages.for("ru");
  const pt = Messages.for("pt-BR");
  for (const c of [0, 1, 2, 5]) console.log(`${en.cartItems({ count: c })} | ${fr.cartItems({ count: c })} | ${ru.cartItems({ count: c })} | ${pt.cartItems({ count: c })}`);
  const n: i64 = 21;
  console.log(ru.cartItems({ count: n }), ru.cartItems({ count: 1.5 }));
  console.log(en.greeting({ name: "Ada" }));
  console.log(fr.greeting({ name: "Ada" }));
  for (const g of [0, 1, 2, 3]) console.log(en.party({ host: "Ann", guests: g, guest: "Bob" }));
  // French has no "party", so the source's is shown.
  console.log(fr.party({ host: "Ann", guests: 3, guest: "Bob" }));
  console.log(`${en.pronoun({ gender: "female" })} | ${en.pronoun({ gender: "x" })} | ${pt.pronoun({ gender: "female" })}`);
  for (const p of [1, 2, 3, 4, 11, 22]) console.log(`${en.place({ pos: p })} | ${fr.place({ pos: p }).slice(15)}`);
  console.log(`${en.total({ amount: 1250 })} | ${ru.total({ amount: 3.5 })}`);
  console.log(`${en.title()} ${en.locale} | ${fr.title()} ${fr.locale} | ${pt.title()} ${pt.locale} | ${ru.title()} ${ru.locale}`);
  console.log(`${Messages.for("PT_br").title()} | ${Messages.for("pt").locale} | ${Messages.for("de").locale}`);
}
