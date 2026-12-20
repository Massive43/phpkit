#!/usr/bin/env python3
# tg-toolbot.py — wizard + live progress + auto-discover tools
import os, sys, json, asyncio, subprocess, re, time
from telegram import Update
from telegram.ext import (
    Application, CommandHandler, MessageHandler,
    filters, ContextTypes, ConversationHandler
)

# ══════════════════════════════════════════════════════════════
#  CONFIG
# ══════════════════════════════════════════════════════════════
TG_TOKEN = "7950551503:AAF-l2J2_JblgEh4dVB1q06CdozciMf7-Nc"
ALLOWED_USERS = [6171132389]     # chat_id lo

BASE_DIR = os.path.dirname(os.path.abspath(__file__))

if os.path.isdir(os.path.join(BASE_DIR, "tools")):
    TOOL_DIR = os.path.join(BASE_DIR, "tools")
else:
    TOOL_DIR = BASE_DIR

TEMP_DIR = os.path.join(BASE_DIR, "tmp")
TIMEOUT = 1800
os.makedirs(TEMP_DIR, exist_ok=True)

STATE = range(1)
ANSI_RE = re.compile(r"\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])")

def strip_ansi(s):
    return ANSI_RE.sub("", s)

# ══════════════════════════════════════════════════════════════
#  AUTO-DISCOVER TOOLS
# ══════════════════════════════════════════════════════════════
def discover_tools():
    tools = {}
    if not os.path.isdir(TOOL_DIR):
        return tools
    for name in sorted(os.listdir(TOOL_DIR)):
        d = os.path.join(TOOL_DIR, name)
        manifest = os.path.join(d, "tool.json")
        main = os.path.join(d, "main.py")
        if os.path.isdir(d) and os.path.isfile(manifest) and os.path.isfile(main):
            try:
                with open(manifest, "r", encoding="utf-8") as f:
                    meta = json.load(f)
                meta["_dir"] = d
                meta["_main"] = main
                tools[name] = meta
            except Exception as e:
                print(f"[!] {name} manifest error: {e}")
    return tools

def is_allowed(update: Update) -> bool:
    return update.effective_user.id in ALLOWED_USERS

def build_command(meta, answers):
    tpl = meta.get("command") or ["python3", "main.py"]
    cmd = [sys.executable, meta["_main"]]
    args = tpl[1:] if tpl[0].endswith("main.py") else tpl
    for a in args:
        s = a
        for k, v in answers.items():
            s = s.replace("{%s}" % k, str(v))
        cmd.append(s)
    return cmd

# ══════════════════════════════════════════════════════════════
#  PROGRESS PARSER
# ══════════════════════════════════════════════════════════════
def parse_progress(line: str):
    m = re.search(r'Selesai\s+(\d+)\s*/\s*(\d+)', line)
    if m:
        cur, total = int(m.group(1)), int(m.group(2))
        return {"type": "progress", "current": cur, "total": total}
    m = re.search(r'Checked:\s*(\d+)\s*\|\s*Good:\s*(\d+)\s*\|\s*Bad:\s*(\d+)', line)
    if m:
        return {"type": "progress", "current": int(m.group(1)),
                "good": int(m.group(2)), "bad": int(m.group(3))}
    m = re.search(r'Total checked:\s*(\d+)', line)
    if m:
        return {"type": "done", "total": int(m.group(1))}
    m = re.search(r'Good logins:\s*(\d+)', line)
    if m:
        return {"type": "summary_good", "good": int(m.group(1))}
    m = re.search(r'Bad logins:\s*(\d+)', line)
    if m:
        return {"type": "summary_bad", "bad": int(m.group(1))}
    return None

def make_progress_bar(percent, width=20):
    filled = int(width * percent / 100)
    return "█" * filled + "░" * (width - filled)

# ══════════════════════════════════════════════════════════════
#  RUN + STREAM
# ══════════════════════════════════════════════════════════════
async def run_tool_stream(update: Update, meta, answers):
    cmd = build_command(meta, answers)
    cwd = meta["_dir"]

    progress_msg = await update.message.reply_text(
        f"⏳ Menjalankan `/{meta.get('name','tool')}`...\n"
        f"`{'░'*20}` 0%",
        parse_mode="Markdown"
    )

    proc = await asyncio.create_subprocess_exec(
        *cmd,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.STDOUT,
        cwd=cwd,
    )

    last_edit = 0
    last_text = ""
    output_lines = []
    total_known = None
    stats = {"good": 0, "bad": 0, "current": 0}

    async for raw in proc.stdout:
        line = raw.decode("utf-8", "replace").rstrip()
        output_lines.append(strip_ansi(line))
        p = parse_progress(line)
        now = time.time()
        if p:
            if p["type"] == "progress":
                stats["current"] = p.get("current", 0)
                if p.get("total"):
                    stats["total"] = p["total"]
                    total_known = p["total"]
                if p.get("good") is not None:
                    stats["good"] = p["good"]
                    stats["bad"] = p["bad"]
                percent = int(stats["current"] * 100 / total_known) if total_known else 0
                if now - last_edit >= 2.0 or last_edit == 0:
                    bar = make_progress_bar(percent)
                    extra = f"\n✅ {stats.get('good',0)} | ❌ {stats.get('bad',0)}"
                    txt = (f"⏳ Menjalankan `/{meta.get('name','tool')}`...\n"
                           f"`{bar}` {percent}% ({stats['current']}/{total_known or '?'}){extra}")
                    if txt != last_text:
                        try:
                            await progress_msg.edit_text(txt, parse_mode="Markdown")
                            last_text = txt
                        except Exception:
                            pass
                        last_edit = now
            elif p["type"] == "done":
                stats["done"] = p["total"]

    rc = await proc.wait()
    try:
        percent = int(stats.get("current", 0) * 100 / total_known) if total_known else (100 if rc == 0 else 0)
        bar = make_progress_bar(percent)
        extra = f"\n✅ {stats.get('good',0)} | ❌ {stats.get('bad',0)}"
        await progress_msg.edit_text(
            f"✅ Selesai `/{meta.get('name','tool')}` (exit {rc})\n"
            f"`{bar}` {percent}% ({stats.get('current',0)}/{total_known or '?'}){extra}",
            parse_mode="Markdown"
        )
    except Exception:
        pass

    text = "\n".join(output_lines)
    if text:
        await send_long(update, text)
    await send_output_files(update, meta)
    return rc, text

async def send_long(update: Update, text: str):
    if len(text) <= 4000:
        await update.message.reply_text(text)
    else:
        fn = os.path.join(TEMP_DIR, "output.txt")
        with open(fn, "w", encoding="utf-8") as f:
            f.write(text)
        with open(fn, "rb") as f:
            await update.message.reply_document(f, filename="output.txt")

async def send_output_files(update: Update, meta):
    for fname in meta.get("outputs", []):
        path = os.path.join(meta["_dir"], fname)
        if os.path.isfile(path) and os.path.getsize(path) > 0:
            with open(path, "rb") as f:
                await update.message.reply_document(f, filename=fname)

# ══════════════════════════════════════════════════════════════
#  WIZARD
# ══════════════════════════════════════════════════════════════
async def cmd_help(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    tools = discover_tools()
    lines = ["🤖 *Tool Bot*\n"]
    if not tools:
        lines.append("_Tidak ada tool di folder tools/_")
    else:
        for name, meta in tools.items():
            lines.append(f"• /{name} — {meta.get('desc','')}")
    lines.append("\nKetik /<tool> untuk wizard.")
    lines.append("/shell <cmd> — shell bebas")
    await update.message.reply_text("\n".join(lines), parse_mode="Markdown")

async def start_tool(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if not is_allowed(update): return ConversationHandler.END
    tools = discover_tools()
    key = update.message.text.split()[0][1:].lower()
    if key not in tools:
        await update.message.reply_text(f"Tool '{key}' tidak ada. Cek /help")
        return ConversationHandler.END
    meta = tools[key]
    inputs = meta.get("inputs", [])
    if not inputs:
        await run_tool_stream(update, meta, {})
        return ConversationHandler.END
    ctx.user_data.clear()
    ctx.user_data.update({"tool": key, "meta": meta, "inputs": inputs, "answers": {}, "idx": 0})
    await ask_next(update, ctx)
    return STATE[0]

async def ask_next(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    idx = ctx.user_data["idx"]
    inputs = ctx.user_data["inputs"]
    if idx >= len(inputs):
        meta = ctx.user_data["meta"]; answers = ctx.user_data["answers"]
        await run_tool_stream(update, meta, answers)
        ctx.user_data.clear()
        return ConversationHandler.END
    inp = inputs[idx]
    label = inp.get("label", inp["key"]); typ = inp.get("type", "text")
    default = inp.get("default", ""); req = inp.get("required", True)
    hint = "Kirim file .txt ATAU ketik teks" if typ == "file_or_text" else (
        f"Ketik angka (default: {default})" if typ == "number" and default != "" else
        "Ketik angka" if typ == "number" else "Ketik teks")
    if not req: hint += " — /skip untuk kosongkan"
    await update.message.reply_text(f"📥 {label}\n{hint}")

async def handle_input(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if not is_allowed(update): return ConversationHandler.END
    inputs = ctx.user_data.get("inputs")
    if not inputs: return ConversationHandler.END
    inp = inputs[ctx.user_data["idx"]]
    typ = inp.get("type", "text"); key = inp["key"]

    if typ == "number":
        txt = (update.message.text or "").strip()
        if txt.startswith("/skip"):
            ctx.user_data["answers"][key] = inp.get("default")
        else:
            try: ctx.user_data["answers"][key] = int(txt)
            except ValueError:
                await update.message.reply_text("Harus angka. Coba lagi."); return STATE[0]
    elif typ == "file_or_text":
        if update.message.document:
            doc = update.message.document
            fn = os.path.join(TEMP_DIR, doc.file_name or "input.txt")
            file = await doc.get_file()
            await file.download_to_drive(fn)
            ctx.user_data["answers"][key] = fn
            await update.message.reply_text(f"📎 File diterima: {fn}")
        else:
            txt = (update.message.text or "").strip()
            if txt.startswith("/skip"):
                ctx.user_data["answers"][key] = inp.get("default", "")
            else:
                fn = os.path.join(TEMP_DIR, f"input_{key}.txt")
                with open(fn, "w", encoding="utf-8") as f: f.write(txt)
                ctx.user_data["answers"][key] = fn
                await update.message.reply_text(f"📝 Teks disimpan ke {fn}")
    else:
        txt = (update.message.text or "").strip()
        ctx.user_data["answers"][key] = inp.get("default", "") if txt.startswith("/skip") else txt

    ctx.user_data["idx"] += 1
    await ask_next(update, ctx)
    return STATE[0]

async def cmd_skip(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    return await handle_input(update, ctx)

async def cmd_cancel(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    ctx.user_data.clear()
    await update.message.reply_text("❌ Dibatalkan.")
    return ConversationHandler.END

async def cmd_shell(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if not is_allowed(update): return
    cmd = " ".join(ctx.args)
    if not cmd: return await update.message.reply_text("Usage: /shell <cmd>")
    await update.message.chat.send_action("typing")
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=TIMEOUT)
        out = strip_ansi((r.stdout or "") + (r.stderr or ""))
        await send_long(update, f"$ {cmd}\n\n{out.strip() or '[no output]'}")
    except Exception as e:
        await update.message.reply_text(f"[error] {e}")

# ══════════════════════════════════════════════════════════════
def main():
    tools = discover_tools()
    print(f"[*] TOOL_DIR  : {TOOL_DIR}")
    print(f"[*] Tools     : {', '.join(tools.keys()) if tools else 'none'}")
    app = Application.builder().token(TG_TOKEN).build()
    app.add_handler(CommandHandler("help", cmd_help))
    app.add_handler(CommandHandler("shell", cmd_shell))
    if tools:
        conv = ConversationHandler(
            entry_points=[CommandHandler(list(tools.keys()), start_tool)],
            states={STATE[0]: [
                MessageHandler(filters.Document.ALL | filters.TEXT, handle_input),
                CommandHandler("skip", cmd_skip),
                CommandHandler("cancel", cmd_cancel),
            ]},
            fallbacks=[CommandHandler("cancel", cmd_cancel)],
        )
        app.add_handler(conv)
    else:
        print("[!] Tidak ada tool, ConversationHandler tidak didaftarkan.")
    print("[*] Bot running...")
    app.run_polling()

if __name__ == "__main__":
    main()
