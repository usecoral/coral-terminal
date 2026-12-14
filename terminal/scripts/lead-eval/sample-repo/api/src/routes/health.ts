import { Router } from "express";
import { query } from "../db";

export const healthRouter = Router();

healthRouter.get("/", async (_req, res) => {
  await query("select 1");
  res.json({ ok: true });
});
