import type { NextFunction, Request, Response } from "express";
import { HttpError } from "./errors";

export function requireUser(req: Request, _res: Response, next: NextFunction) {
  const token = req.header("authorization")?.replace("Bearer ", "");
  if (!token) return next(new HttpError(401, "sign in first"));
  (req as any).userId = token.split(".")[0];
  next();
}
