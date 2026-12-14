import { Router } from "express";
import { query } from "../db";
import { requireUser } from "../lib/auth";
import type { Item } from "../models/item";

export const itemsRouter = Router();
itemsRouter.use(requireUser);

itemsRouter.get("/", async (req, res) => {
  const items = await query<Item>("select * from items where owner_id = $1", [(req as any).userId]);
  res.json(items);
});

itemsRouter.post("/", async (req, res) => {
  try {
    const [item] = await query<Item>("insert into items (owner_id, title) values ($1, $2) returning *",
      [(req as any).userId, req.body.title]);
    res.status(201).json(item);
  } catch (e) {
    res.status(500).json({ error: String(e) });
  }
});

itemsRouter.post("/:id/lend", async (req, res) => {
  try {
    const [item] = await query<Item>("update items set borrower = $1, due_at = $2 where id = $3 returning *",
      [req.body.borrower, req.body.dueAt, req.params.id]);
    res.json(item);
  } catch (e) {
    res.status(500).json({ error: String(e) });
  }
});
