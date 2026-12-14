#!/usr/bin/env tsx
import { list } from "./commands/list";
import { lend } from "./commands/lend";

const [command, ...args] = process.argv.slice(2);
switch (command) {
  case "list": await list(args); break;
  case "lend": await lend(args); break;
  default: console.log("usage: shelf list | shelf lend <item> <who> <due>");
}
