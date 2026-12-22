import Foundation

/// Running notebook cells. A small Python program sits between Tern and a Jupyter kernel: it reads one
/// request per line and writes one event per line.
public enum NotebookKernel {
    /// The program, in the environment the notebook's Python would run in, with ipykernel laid on top.
    public static func command(for notebook: URL, choice: EnvironmentChoice, uv: URL) -> Command {
        var arguments = ["run"]
        switch choice {
        case .project(let project, _): arguments += ["--project", project.root.path]
        case .manual(let environment), .folder(let environment): arguments += ["--no-project", "--python", environment.python.path]
        case .script, .none: arguments += ["--no-project"]
        }
        arguments += ["--with", "ipykernel", "python", "-u", "-c", script]
        // Code in a notebook expects to start beside it.
        return Command(uv, arguments, in: notebook.deletingLastPathComponent())
    }

    public static let script = #"""
import json, os, queue, subprocess, sys, threading

# Events go where stdout pointed at the start; nothing else may write there.
out = os.fdopen(os.dup(1), "w", encoding="utf-8")
os.dup2(2, 1)
lock = threading.Lock()

def emit(**event):
    with lock:
        out.write(json.dumps(event) + "\n")
        out.flush()

from jupyter_client import KernelManager
from jupyter_client.kernelspec import KernelSpec

manager = KernelManager()
# This Python, not whichever "python3" kernel happens to be installed for the user.
manager._kernel_spec = KernelSpec(argv=[sys.executable, "-m", "ipykernel_launcher", "-f", "{connection_file}"],
                                  language="python", display_name="Python 3")
manager.start_kernel(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
client = manager.client()
client.start_channels()
client.wait_for_ready(timeout=60)
requests = queue.Queue()

def finish():
    try:
        manager.shutdown_kernel(now=True)
    finally:
        os._exit(0)

def read():
    for line in sys.stdin:
        request = json.loads(line)
        if request["do"] == "interrupt":
            manager.interrupt_kernel()
        else:
            requests.put(request)
    finish()

threading.Thread(target=read, daemon=True).start()
emit(event="ready")

def alive():
    if not manager.is_alive():
        emit(event="died")
        os._exit(1)

while True:
    request = requests.get()
    cell = request["cell"]
    sent = client.execute(request["code"], allow_stdin=False)
    while True:
        try:
            message = client.get_iopub_msg(timeout=0.5)
        except queue.Empty:
            alive()
            continue
        if message["parent_header"].get("msg_id") != sent:
            continue
        kind, content = message["msg_type"], message["content"]
        if kind == "status" and content["execution_state"] == "idle":
            break
        if kind == "execute_input":
            emit(event="count", cell=cell, count=content["execution_count"])
        elif kind == "stream":
            emit(event="output", cell=cell, output={"output_type": kind, "name": content["name"], "text": content["text"]})
        elif kind in ("display_data", "execute_result"):
            output = {"output_type": kind, "data": content["data"], "metadata": content.get("metadata", {})}
            if kind == "execute_result":
                output["execution_count"] = content["execution_count"]
            emit(event="output", cell=cell, output=output)
        elif kind == "error":
            emit(event="output", cell=cell, output={"output_type": kind, "ename": content["ename"],
                                                    "evalue": content["evalue"], "traceback": content["traceback"]})
        elif kind == "clear_output":
            emit(event="clear", cell=cell, wait=content.get("wait", False))
    status = "error"
    while True:
        try:
            reply = client.get_shell_msg(timeout=5)
        except queue.Empty:
            alive()
            break
        if reply["parent_header"].get("msg_id") == sent:
            status = reply["content"]["status"]
            break
    emit(event="done", cell=cell, status=status)
"""#
}
