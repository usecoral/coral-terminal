import { call } from "../client";

export async function lend([id, borrower, dueAt]: string[]) {
  await call(`/items/${id}/lend`, { method: "POST", body: JSON.stringify({ borrower, dueAt }) });
  console.log(`lent to ${borrower}`);
}
