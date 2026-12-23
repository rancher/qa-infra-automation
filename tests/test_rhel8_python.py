"""Exercise the first Linux task without requiring an EC2 host or package manager."""

import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

import yaml


ANSIBLE = Path(__file__).resolve().parents[1] / "ansible"


class Rhel8PythonTest(unittest.TestCase):
    def test_both_default_playbooks_bootstrap_before_ping_or_facts(self):
        for product in ("k3s", "rke2"):
            with self.subTest(product=product):
                path = ANSIBLE / product / "default" / f"{product}-playbook.yml"
                plays = yaml.safe_load(path.read_text(encoding="utf-8"))
                linux = next(play for play in plays if play["hosts"] != "localhost")
                self.assertFalse(linux["gather_facts"])
                self.assertEqual(linux["pre_tasks"][0].get("ansible.builtin.import_role"),
                                 {"name": "setup", "tasks_from": "connection"})
                if product == "rke2":
                    self.assertIn("!windows_workers", linux["hosts"])


@unittest.skipUnless(shutil.which("ansible-playbook"), "ansible-playbook is required")
class Rhel8PythonRuntimeTest(unittest.TestCase):
    @staticmethod
    def make_dnf(root, fail_install):
        install = "exit 42" if fail_install else f"ln -sf {shlex.quote(sys.executable)} python3.9"
        dnf = root / "dnf"
        dnf.write_text(
            '#!/bin/sh\ncd "$(dirname "$0")" || exit 1\necho "$*" >> calls\n'
            f'if [ "$*" = "-y install python39" ]; then {install}; fi\n',
            encoding="utf-8",
        )
        dnf.chmod(0o755)

    def run_connection(self, release="8.10", *, explicit=False, fail_install=False, old_python=False):
        # Only replace OS paths and dnf. Ansible runs the probe, interpreter
        # discovery and the real wait_for_connection ping twice on localhost.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            python = root / "python3.9"
            if old_python:
                python.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
                python.chmod(0o755)
            (root / "os-release").write_text(f"ID=rhel\nVERSION_ID={release}\n", encoding="utf-8")

            self.make_dnf(root, fail_install)

            tasks = yaml.safe_load((ANSIBLE / "roles/setup/tasks/connection.yml").read_text(encoding="utf-8"))
            for task in tasks:
                if "ansible.builtin.raw" in task:
                    script = task["ansible.builtin.raw"].replace("/etc/os-release", str(root / "os-release"))
                    task["ansible.builtin.raw"] = script.replace("/usr/bin/python3.9", str(python))
                if "ansible.builtin.wait_for_connection" in task:
                    task["ansible.builtin.wait_for_connection"].update(delay=0, timeout=4)

            variables = {
                "ansible_connection": "local",
                "ansible_become": False,
                # Keep discovery from silently using the host's /usr/bin/python3 before the install.
                "ansible_interpreter_python_fallback": [str(python), shutil.which("false")],
            }
            if explicit:
                variables["ansible_python_interpreter"] = sys.executable
            elif release != "8.10":
                variables["ansible_interpreter_python_fallback"] = [sys.executable]

            play = {"hosts": "all", "gather_facts": False, "vars": variables, "tasks": tasks * 2}
            (root / "run.yml").write_text(yaml.safe_dump([play]), encoding="utf-8")
            result = subprocess.run(
                ["ansible-playbook", "-i", "fixture,", "run.yml"], cwd=root,
                env={**os.environ, "PATH": str(root) + os.pathsep + os.environ["PATH"]},
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=45,
            )
            calls = root / "calls"
            return result, calls.read_text(encoding="utf-8").splitlines() if calls.exists() else []

    def test_missing_or_old_python_is_bootstrapped_once_before_ping(self):
        for old_python in (False, True):
            with self.subTest(old_python=old_python):
                result, calls = self.run_connection(old_python=old_python)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(calls, ["-y module enable python39", "-y install python39"])

    def test_install_error_stops_before_the_ping_timeout(self):
        result, calls = self.run_connection(fail_install=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("-y install python39", calls)
        self.assertNotIn("timed out waiting for ping", result.stdout)

    def test_explicit_interpreter_and_other_releases_skip_dnf(self):
        for options in ({"explicit": True}, {"release": "9.6"}):
            with self.subTest(options=options):
                result, calls = self.run_connection(**options)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(calls, [])
