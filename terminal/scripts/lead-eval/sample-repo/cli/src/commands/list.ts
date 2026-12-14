import { call } from "../client";

export async function list(_args: string[]) {
  const items = await call<any[]>("/items");
  for (const item of items) console.log(`${item.title}${item.borrower ? ` (lent to ${item.borrower})` : ""}`);
}
