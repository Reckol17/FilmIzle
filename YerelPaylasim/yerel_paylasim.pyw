import html
import http.server
import io
import mimetypes
import os
import shutil
import socket
import socketserver
import tempfile
import threading
import tkinter as tk
from datetime import datetime
from tkinter import filedialog, messagebox, ttk
import urllib.parse
import webbrowser
import zipfile


def get_local_ip() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            return s.getsockname()[0]
    except OSError:
        try:
            return socket.gethostbyname(socket.gethostname())
        except OSError:
            return "127.0.0.1"


def format_size(num_bytes: int) -> str:
    units = ["B", "KB", "MB", "GB", "TB"]
    size = float(num_bytes)
    for unit in units:
        if size < 1024.0 or unit == units[-1]:
            return f"{size:.1f} {unit}" if unit != "B" else f"{int(size)} B"
        size /= 1024.0
    return f"{num_bytes} B"


def get_path_size(path: str) -> int:
    if os.path.isfile(path):
        return os.path.getsize(path)
    total = 0
    for root, _, files in os.walk(path):
        for f in files:
            fp = os.path.join(root, f)
            try:
                total += os.path.getsize(fp)
            except OSError:
                pass
    return total


def find_free_port(preferred: int = 8080) -> int:
    for port in range(preferred, preferred + 20):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            try:
                s.bind(("0.0.0.0", port))
                return port
            except OSError:
                continue
    return preferred


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class ShareServerState:
    def __init__(self, log_callback):
        self.items: list[dict] = []
        self.lock = threading.Lock()
        self.log_callback = log_callback

    def set_items(self, paths: list[str]):
        new_items = []
        for p in paths:
            if not os.path.exists(p):
                continue
            is_dir = os.path.isdir(p)
            name = os.path.basename(os.path.normpath(p)) or p
            size = get_path_size(p)
            new_items.append({
                "path": p,
                "name": name,
                "is_dir": is_dir,
                "size": size,
                "size_str": format_size(size),
            })
        with self.lock:
            self.items = new_items

    def get_items(self) -> list[dict]:
        with self.lock:
            return list(self.items)

    def log(self, msg: str):
        if self.log_callback:
            self.log_callback(msg)


def make_handler(state: ShareServerState):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format, *args):
            pass

        def _send_bytes(self, status: int, content_type: str, data: bytes):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def _stream_file(self, file_path: str, download_name: str, content_type: str = "application/octet-stream"):
            file_size = os.path.getsize(file_path)
            quoted = urllib.parse.quote(download_name)
            ascii_name = download_name.encode("ascii", "ignore").decode("ascii") or "dosya"
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(file_size))
            self.send_header(
                "Content-Disposition",
                f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{quoted}",
            )
            self.end_headers()
            with open(file_path, "rb") as f:
                while True:
                    chunk = f.read(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk)

        def _build_zip_and_stream(self, items: list[dict], zip_name: str):
            tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".zip")
            tmp_path = tmp.name
            tmp.close()
            try:
                with zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                    for item in items:
                        src = item["path"]
                        base_name = item["name"]
                        if os.path.isfile(src):
                            zf.write(src, arcname=base_name)
                        elif os.path.isdir(src):
                            for root, _, files in os.walk(src):
                                for file in files:
                                    full_path = os.path.join(root, file)
                                    rel = os.path.relpath(full_path, os.path.dirname(src))
                                    zf.write(full_path, arcname=rel)
                self._stream_file(tmp_path, zip_name, "application/zip")
            finally:
                try:
                    os.remove(tmp_path)
                except OSError:
                    pass

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path

            if path == "/favicon.ico":
                self.send_response(204)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            items = state.get_items()
            client_ip = self.client_address[0]

            if path == "/" or path == "/index.html":
                cards_html = []
                total_bytes = sum(i["size"] for i in items)
                for idx, item in enumerate(items):
                    safe_name = html.escape(item["name"])
                    badge = "KLASÖR (ZIP)" if item["is_dir"] else "DOSYA"
                    btn_text = "ZIP İndir" if item["is_dir"] else "İndir"
                    cards_html.append(
                        f"""
                        <div class="item">
                          <div class="meta">
                            <div class="name">{safe_name}</div>
                            <div class="sub"><span class="badge">{badge}</span> &bull; {item['size_str']}</div>
                          </div>
                          <a class="btn" href="/download/{idx}">{btn_text}</a>
                        </div>
                        """
                    )

                if not cards_html:
                    list_section = '<div class="empty">Henüz paylaşılan dosya yok. Windows uygulamasından dosya veya klasör seçin.</div>'
                else:
                    list_section = "\n".join(cards_html)

                all_btn = ""
                if len(items) > 1:
                    all_btn = '<a class="btn btn-all" href="/download-all">Tümünü ZIP Olarak İndir</a>'

                page = f"""<!DOCTYPE html>
<html lang="tr">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>Yerel Dosya Paylaşımı</title>
  <style>
    * {{ box-sizing: border-box; }}
    body {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      background: #0f172a;
      color: #f8fafc;
      margin: 0;
      padding: 24px 16px;
      display: flex;
      justify-content: center;
    }}
    .wrap {{
      width: 100%;
      max-width: 680px;
    }}
    .header {{
      background: #1e293b;
      border: 1px solid #334155;
      border-radius: 16px;
      padding: 20px 24px;
      margin-bottom: 16px;
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 12px;
      flex-wrap: wrap;
    }}
    .header h1 {{
      margin: 0 0 4px;
      font-size: 1.25rem;
    }}
    .header p {{
      margin: 0;
      color: #94a3b8;
      font-size: 0.9rem;
    }}
    .actions {{
      display: flex;
      gap: 10px;
      flex-wrap: wrap;
    }}
    .list {{
      display: flex;
      flex-direction: column;
      gap: 10px;
    }}
    .item {{
      background: #1e293b;
      border: 1px solid #334155;
      border-radius: 14px;
      padding: 16px 20px;
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 16px;
    }}
    .meta {{
      min-width: 0;
      flex: 1;
    }}
    .name {{
      font-weight: 600;
      font-size: 1rem;
      word-break: break-word;
      margin-bottom: 4px;
    }}
    .sub {{
      color: #94a3b8;
      font-size: 0.85rem;
    }}
    .badge {{
      display: inline-block;
      background: #334155;
      color: #cbd5e1;
      padding: 2px 8px;
      border-radius: 999px;
      font-size: 0.72rem;
      font-weight: 600;
    }}
    .btn {{
      display: inline-block;
      background: #3b82f6;
      color: #fff;
      text-decoration: none;
      padding: 10px 18px;
      border-radius: 10px;
      font-weight: 600;
      font-size: 0.9rem;
      white-space: nowrap;
      border: none;
      cursor: pointer;
    }}
    .btn:hover {{ background: #2563eb; }}
    .btn-all {{ background: #10b981; }}
    .btn-all:hover {{ background: #059669; }}
    .btn-ghost {{
      background: #334155;
      color: #e2e8f0;
    }}
    .btn-ghost:hover {{ background: #475569; }}
    .empty {{
      background: #1e293b;
      border: 1px dashed #475569;
      border-radius: 14px;
      padding: 36px 20px;
      text-align: center;
      color: #94a3b8;
    }}
  </style>
</head>
<body>
  <div class="wrap">
    <div class="header">
      <div>
        <h1>Yerel Dosya Paylaşımı</h1>
        <p>{len(items)} öğe &bull; Toplam {format_size(total_bytes)}</p>
      </div>
      <div class="actions">
        {all_btn}
        <a class="btn btn-ghost" href="/">Yenile</a>
      </div>
    </div>
    <div class="list">
      {list_section}
    </div>
  </div>
</body>
</html>"""
                self._send_bytes(200, "text/html; charset=utf-8", page.encode("utf-8"))
                return

            if path == "/download-all":
                if not items:
                    self._send_bytes(404, "text/plain; charset=utf-8", b"Paylasilan dosya yok.")
                    return
                state.log(f"{client_ip} -> Tüm dosyalar (ZIP) indiriliyor...")
                try:
                    self._build_zip_and_stream(items, "paylasilan_dosyalar.zip")
                    state.log(f"{client_ip} -> paylasilan_dosyalar.zip tamamlandı.")
                except (BrokenPipeError, ConnectionResetError):
                    state.log(f"{client_ip} -> İndirme iptal edildi.")
                return

            if path.startswith("/download/"):
                try:
                    idx = int(path.split("/download/", 1)[1])
                    item = items[idx]
                except (ValueError, IndexError):
                    self._send_bytes(404, "text/plain; charset=utf-8", b"Dosya bulunamadi.")
                    return

                if not os.path.exists(item["path"]):
                    self._send_bytes(404, "text/plain; charset=utf-8", b"Kaynak artik mevcut degil.")
                    return

                state.log(f"{client_ip} -> {item['name']} indiriliyor...")
                try:
                    if item["is_dir"]:
                        self._build_zip_and_stream([item], f"{item['name']}.zip")
                    else:
                        mime, _ = mimetypes.guess_type(item["path"])
                        self._stream_file(item["path"], item["name"], mime or "application/octet-stream")
                    state.log(f"{client_ip} -> {item['name']} tamamlandı.")
                except (BrokenPipeError, ConnectionResetError):
                    state.log(f"{client_ip} -> {item['name']} indirmesi kesildi.")
                return

            self._send_bytes(404, "text/plain; charset=utf-8", b"Sayfa bulunamadi.")

    return Handler


class ShareApp(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Yerel Dosya Paylaşımı")
        self.geometry("720x580")
        self.minsize(640, 500)
        self.configure(bg="#0f172a")

        self.selected_paths: list[str] = []
        self.server: ThreadingHTTPServer | None = None
        self.server_thread: threading.Thread | None = None
        self.state = ShareServerState(self._append_log_threadsafe)

        self.local_ip = get_local_ip()
        self.port_var = tk.StringVar(value=str(find_free_port(8080)))
        self.url_var = tk.StringVar(value="Sunucu kapalı")
        self.status_var = tk.StringVar(value="Durduruldu")

        self._build_styles()
        self._build_ui()
        self.protocol("WM_DELETE_WINDOW", self._on_close)

    def _build_styles(self):
        style = ttk.Style(self)
        style.theme_use("clam")
        style.configure("Treeview",
                        background="#1e293b",
                        foreground="#f8fafc",
                        fieldbackground="#1e293b",
                        rowheight=28,
                        borderwidth=0,
                        font=("Segoe UI", 10))
        style.configure("Treeview.Heading",
                        background="#334155",
                        foreground="#e2e8f0",
                        font=("Segoe UI", 9, "bold"),
                        relief="flat")
        style.map("Treeview", background=[("selected", "#3b82f6")])

    def _build_ui(self):
        # Üst Başlık & Durum Kartı
        top = tk.Frame(self, bg="#1e293b", padx=16, pady=14, highlightthickness=1, highlightbackground="#334155")
        top.pack(fill="x", padx=16, pady=(16, 10))

        title_row = tk.Frame(top, bg="#1e293b")
        title_row.pack(fill="x")
        tk.Label(title_row, text="Yerel Ağ Dosya Paylaşımı", bg="#1e293b", fg="#f8fafc",
                 font=("Segoe UI", 14, "bold")).pack(side="left")

        self.status_lbl = tk.Label(title_row, textvariable=self.status_var, bg="#334155", fg="#fca5a5",
                                   font=("Segoe UI", 9, "bold"), padx=10, pady=3)
        self.status_lbl.pack(side="right")

        url_row = tk.Frame(top, bg="#1e293b")
        url_row.pack(fill="x", pady=(10, 0))

        tk.Label(url_row, text="Adres:", bg="#1e293b", fg="#94a3b8", font=("Segoe UI", 10)).pack(side="left")
        self.url_entry = tk.Entry(url_row, textvariable=self.url_var, state="readonly",
                                  readonlybackground="#0f172a", fg="#38bdf8",
                                  font=("Consolas", 11, "bold"), relief="flat", bd=6)
        self.url_entry.pack(side="left", fill="x", expand=True, padx=(8, 8))

        self._make_btn(url_row, "Kopyala", self._copy_url, "#334155").pack(side="left", padx=(0, 6))
        self._make_btn(url_row, "Aç", self._open_browser, "#334155").pack(side="left")

        # Dosya Seçim Araç Çubuğu
        bar = tk.Frame(self, bg="#0f172a")
        bar.pack(fill="x", padx=16, pady=(0, 8))

        self._make_btn(bar, "+ Dosya Seç", self._add_files, "#3b82f6").pack(side="left", padx=(0, 8))
        self._make_btn(bar, "+ Klasör Seç", self._add_folder, "#3b82f6").pack(side="left", padx=(0, 8))
        self._make_btn(bar, "Seçileni Kaldır", self._remove_selected, "#475569").pack(side="left", padx=(0, 8))
        self._make_btn(bar, "Temizle", self._clear_all, "#475569").pack(side="left")

        port_box = tk.Frame(bar, bg="#0f172a")
        port_box.pack(side="right")
        tk.Label(port_box, text="Port:", bg="#0f172a", fg="#94a3b8", font=("Segoe UI", 9)).pack(side="left", padx=(0, 4))
        tk.Entry(port_box, textvariable=self.port_var, width=6, bg="#1e293b", fg="#f8fafc",
                 insertbackground="#f8fafc", relief="flat", font=("Consolas", 10), justify="center").pack(side="left")

        # Dosya Listesi
        list_frame = tk.Frame(self, bg="#1e293b", highlightthickness=1, highlightbackground="#334155")
        list_frame.pack(fill="both", expand=True, padx=16, pady=(0, 10))

        self.tree = ttk.Treeview(list_frame, columns=("tur", "boyut", "yol"), show="headings", selectmode="extended")
        self.tree.heading("tur", text="Tür")
        self.tree.heading("boyut", text="Boyut")
        self.tree.heading("yol", text="Dosya / Klasör")
        self.tree.column("tur", width=75, anchor="center", stretch=False)
        self.tree.column("boyut", width=95, anchor="e", stretch=False)
        self.tree.column("yol", width=480, anchor="w")

        vsb = ttk.Scrollbar(list_frame, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=vsb.set)
        self.tree.pack(side="left", fill="both", expand=True)
        vsb.pack(side="right", fill="y")

        # Başlat / Durdur Butonu
        ctrl = tk.Frame(self, bg="#0f172a")
        ctrl.pack(fill="x", padx=16, pady=(0, 10))

        self.toggle_btn = tk.Button(ctrl, text="Paylaşımı Başlat", command=self._toggle_server,
                                    bg="#10b981", fg="#ffffff", activebackground="#059669", activeforeground="#ffffff",
                                    font=("Segoe UI", 11, "bold"), relief="flat", pady=10, cursor="hand2")
        self.toggle_btn.pack(fill="x")

        # Log Alanı
        log_frame = tk.Frame(self, bg="#1e293b", highlightthickness=1, highlightbackground="#334155")
        log_frame.pack(fill="x", padx=16, pady=(0, 16))
        tk.Label(log_frame, text="Etkinlik Günlüğü", bg="#1e293b", fg="#94a3b8",
                 font=("Segoe UI", 9, "bold"), anchor="w", padx=10, pady=4).pack(fill="x")
        self.log_box = tk.Text(log_frame, height=5, bg="#0f172a", fg="#cbd5e1",
                               font=("Consolas", 9), relief="flat", padx=8, pady=6, state="disabled")
        self.log_box.pack(fill="x")

    def _make_btn(self, parent, text, cmd, bg):
        return tk.Button(parent, text=text, command=cmd, bg=bg, fg="#ffffff",
                         activebackground=bg, activeforeground="#ffffff",
                         font=("Segoe UI", 9, "bold"), relief="flat", padx=12, pady=6, cursor="hand2")

    def _append_log_threadsafe(self, msg: str):
        self.after(0, lambda: self._append_log(msg))

    def _append_log(self, msg: str):
        now = datetime.now().strftime("%H:%M:%S")
        self.log_box.configure(state="normal")
        self.log_box.insert("end", f"[{now}] {msg}\n")
        self.log_box.see("end")
        self.log_box.configure(state="disabled")

    def _refresh_tree(self):
        for row in self.tree.get_children():
            self.tree.delete(row)
        self.state.set_items(self.selected_paths)
        for item in self.state.get_items():
            tur = "Klasör" if item["is_dir"] else "Dosya"
            self.tree.insert("", "end", values=(tur, item["size_str"], item["path"]))

    def _add_files(self):
        paths = filedialog.askopenfilenames(title="Paylaşılacak Dosyaları Seçin")
        if not paths:
            return
        added = 0
        for p in paths:
            norm = os.path.normpath(p)
            if norm not in self.selected_paths:
                self.selected_paths.append(norm)
                added += 1
        self._refresh_tree()
        if added:
            self._append_log(f"{added} dosya listeye eklendi.")

    def _add_folder(self):
        folder = filedialog.askdirectory(title="Paylaşılacak Klasörü Seçin")
        if not folder:
            return
        norm = os.path.normpath(folder)
        if norm not in self.selected_paths:
            self.selected_paths.append(norm)
            self._refresh_tree()
            self._append_log(f"Klasör eklendi: {os.path.basename(norm)}")

    def _remove_selected(self):
        selected = self.tree.selection()
        if not selected:
            return
        to_remove = {self.tree.item(i, "values")[2] for i in selected}
        self.selected_paths = [p for p in self.selected_paths if p not in to_remove]
        self._refresh_tree()

    def _clear_all(self):
        self.selected_paths.clear()
        self._refresh_tree()
        self._append_log("Liste temizlendi.")

    def _toggle_server(self):
        if self.server is None:
            self._start_server()
        else:
            self._stop_server()

    def _start_server(self):
        if not self.selected_paths:
            messagebox.showwarning("Dosya Seçilmedi", "Lütfen önce en az bir dosya veya klasör seçin.")
            return
        try:
            port = int(self.port_var.get().strip())
            if not (1 <= port <= 65535):
                raise ValueError
        except ValueError:
            messagebox.showerror("Geçersiz Port", "Port 1 ile 65535 arasında olmalıdır.")
            return

        self.local_ip = get_local_ip()
        handler = make_handler(self.state)
        try:
            self.server = ThreadingHTTPServer(("0.0.0.0", port), handler)
        except OSError as e:
            free_port = find_free_port(port + 1)
            if messagebox.askyesno("Port Meşgul", f"Port {port} kullanımda ({e}).\nPort {free_port} ile başlatılsın mı?"):
                port = free_port
                self.port_var.set(str(port))
                self.server = ThreadingHTTPServer(("0.0.0.0", port), handler)
            else:
                return

        self.server_thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.server_thread.start()

        url = f"http://{self.local_ip}:{port}"
        self.url_var.set(url)
        self.status_var.set("Paylaşılıyor")
        self.status_lbl.configure(fg="#6ee7b7", bg="#064e3b")
        self.toggle_btn.configure(text="Paylaşımı Durdur", bg="#ef4444", activebackground="#dc2626")
        self._append_log(f"Sunucu başlatıldı: {url}")

    def _stop_server(self):
        if self.server is not None:
            try:
                self.server.shutdown()
                self.server.server_close()
            except Exception:
                pass
            self.server = None
            self.server_thread = None
        self.url_var.set("Sunucu kapalı")
        self.status_var.set("Durduruldu")
        self.status_lbl.configure(fg="#fca5a5", bg="#334155")
        self.toggle_btn.configure(text="Paylaşımı Başlat", bg="#10b981", activebackground="#059669")
        self._append_log("Sunucu durduruldu.")

    def _copy_url(self):
        url = self.url_var.get()
        if url.startswith("http"):
            self.clipboard_clear()
            self.clipboard_append(url)
            self._append_log("Adres panoya kopyalandı.")

    def _open_browser(self):
        url = self.url_var.get()
        if url.startswith("http"):
            webbrowser.open(url)

    def _on_close(self):
        self._stop_server()
        self.destroy()


if __name__ == "__main__":
    app = ShareApp()
    app.mainloop()
