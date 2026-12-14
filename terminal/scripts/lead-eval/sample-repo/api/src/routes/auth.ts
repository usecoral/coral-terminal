import { Router } from "express";
import { query } from "../db";
import type { User } from "../models/user";

export const authRouter = Router();

authRouter.post("/login", async (req, res) => {
  const [user] = await query<User>("select * from users where email = $1", [req.body.email]);
  if (!user) return res.status(401).json({ error: "no such user" });
  res.json({ token: `${user.id}.session` });
});
