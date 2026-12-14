import express from "express";
import { config } from "./config";
import { itemsRouter } from "./routes/items";
import { authRouter } from "./routes/auth";
import { healthRouter } from "./routes/health";
import { errorHandler } from "./lib/errors";

const app = express();
app.use(express.json());
app.use("/auth", authRouter);
app.use("/items", itemsRouter);
app.use("/health", healthRouter);
app.use(errorHandler);

app.listen(config.port, () => console.log(`api on ${config.port}`));
