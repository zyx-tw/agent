#!/usr/bin/env python3
"""Checks agent-tasks without GitHub or a daemon: only the owner's issues in the configured repositories are tasks,
a task is filed only in those repositories, and the sweep removes nothing outside the scratch folder."""
import importlib.machinery, importlib.util, json, os, sys, tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
work = tempfile.mkdtemp()
config = {"version": 1, "name": "Mochi", "owner": {"name": "Alex", "github": "alex-example"},
          "tasks": {"repos": ["alex-example/tasks"], "label": "mochi"},
          "paths": {"state": work + "/state", "scratch": work + "/scratch", "socket": work + "/none.sock"}}
json.dump(config, open(work + "/config.json", "w"))
os.environ.update(AGENT_CONFIG=work + "/config.json", GH_BIN=os.path.join(root, "test", "fake-gh"),
                  FAKE_GH_LOG=work + "/gh.log")
loader = importlib.machinery.SourceFileLoader("agent_tasks", os.path.join(root, "scripts", "agent-tasks"))
tasks = importlib.util.module_from_spec(importlib.util.spec_from_loader("agent_tasks", loader))
loader.exec_module(tasks)

failed = []
def expect(ok, what):
    print(("ok: " if ok else "FAIL: ") + what)
    if not ok:
        failed.append(what)

found = tasks.open_issues()
expect(list(found) == ["alex-example/tasks#1"], "only the owner's issue in a configured repository is a task")
search = json.loads(open(work + "/gh.log").readline())
expect("--author" in search and search[search.index("--author") + 1] == "alex-example", "the search asks for the owner's issues")
expect(tasks.view("alex-example/tasks#2") is not None and not tasks.owners(tasks.view("alex-example/tasks#2")),
       "an issue someone else opened fails the owner check on a fresh read")
expect(tasks.WAITING == "waiting-mochi", "a waiting task is labelled waiting-<label>")
try:
    tasks.new_task("other/repo", "x")
    expect(False, "a task outside tasks.repos is refused")
except tasks.Refused:
    expect(True, "a task outside tasks.repos is refused")
os.makedirs(work + "/scratch/alex-example/tasks/1")
os.makedirs(work + "/outside/a/b/c")
expect(tasks.inside_scratch(work + "/scratch/alex-example/tasks/1"), "a task folder is inside the scratch folder")
expect(not tasks.inside_scratch(work + "/scratch/alex-example/tasks/1/../../../../outside/a/b/c"), "a path out of it is not")
os.symlink(work + "/outside/a/b/c", work + "/scratch/alex-example/tasks/9")
expect(not tasks.inside_scratch(work + "/scratch/alex-example/tasks/9"), "a link out of it is not")
try:
    tasks.remove_folder(work + "/outside/a/b/c")
    expect(False, "remove_folder refuses a folder outside the scratch folder")
except OSError:
    expect(os.path.isdir(work + "/outside/a/b/c"), "remove_folder refuses a folder outside the scratch folder")
# A scratch folder that holds a folder the agent keeps sweeps nothing: set to the home folder, or above the state.
kept_scratch = tasks.SCRATCH
for wrong, what in [(tasks.HOME, "the home folder"), (work, "a folder above the state folder"), ("/", "the root folder")]:
    tasks.SCRATCH = wrong
    expect(tasks.scratch_root() is None and not tasks.inside_scratch(wrong + "/alex-example/tasks/1"),
           f"a scratch folder set to {what} is refused")
tasks.SCRATCH = kept_scratch
expect(tasks.scratch_root() is not None, "the scratch folder of the config is taken")
sys.exit(1 if failed else 0)
