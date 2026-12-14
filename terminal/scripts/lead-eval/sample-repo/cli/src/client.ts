export async function call<T>(path: string, init: RequestInit = {}): Promise<T> {
  const res = await fetch((process.env.SHELF_API ?? "http://localhost:3000") + path, {
    ...init,
    headers: { "content-type": "application/json", authorization: `Bearer ${process.env.SHELF_TOKEN}` },
  });
  if (!res.ok) throw new Error(`shelf: ${res.status}`);
  return res.json();
}
