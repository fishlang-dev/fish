// error: namespace 'f' can't share its name with another declaration yet
import f = require("./f");
function main() {
  f();
}
