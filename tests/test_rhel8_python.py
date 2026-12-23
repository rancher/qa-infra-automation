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


def first_linux_play(product):
    path = ANSIBLE / product / "default" / f"{product}-playbook.yml"
    plays = yaml.safe_load(path.read_text(encoding="utf-8"))
    return next(play for play in plays if play["hosts"] != "localhost")


class Rhel8PythonTest(unittest.TestCase):
    def test_both_default_playbooks_bootstrap_before_ping_or_facts(self):
        for product in ("k3s", "rke2"):
            with self.subTest(product=product):
                linux = first_linux_play(product)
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

    @staticmethod
    def refuse_first_connection(root):
        # Use the SSH plugin's actual retry logic, but execute the fixture commands locally.
        ssh = root / "ssh"
        ssh.write_text(
            '#!/bin/sh\n'
            'for arg do [ "$arg" = "-O" ] && exit 1; done\n'
            'if mkdir "$0.refused" 2>/dev/null; then\n'
            '  echo "Connection refused" >&2\n'
            '  exit 255\n'
            'fi\n'
            'exec /bin/sh -c "$arg"\n',
            encoding="utf-8",
        )
        ssh.chmod(0o755)
        return {
            "ansible_connection": "ssh",
            "ansible_ssh_executable": str(ssh),
            "ansible_pipelining": True,
            "ansible_ssh_transfer_method": "piped",
        }

    def run_connection(self, release="8.10", *, explicit=None, fail_install=False, old_python=False,
                       installed=False, product="rke2", cli_args=(), refuse_first=False, banner=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            python = root / "python3.9"
            if installed:
                python.symlink_to(sys.executable)
            if release is not None:
                (root / "os-release").write_text(f"ID=rhel\nVERSION_ID={release}\n", encoding="utf-8")

            self.make_dnf(root, fail_install)

            # Import the fixture through the real playbook entry so Ansible applies its tags.
            role_path = Path("roles/setup/tasks/connection.yml")
            source = (ANSIBLE / role_path).read_text(encoding="utf-8")
            source = source.replace("/etc/os-release", str(root / "os-release"))
            tasks = yaml.safe_load(source.replace("/usr/bin/python3.9", str(python)))
            for task in tasks:
                if banner and task.get("register") == "setup_python_probe":
                    task["ansible.builtin.raw"] = "echo '/etc/motd: welcome'\n" + task["ansible.builtin.raw"]
                if "ansible.builtin.wait_for_connection" in task:
                    task["ansible.builtin.wait_for_connection"].update(delay=0, timeout=4)
                    task["register"] = "fixture_ping"
            (root / role_path).parent.mkdir(parents=True)
            (root / role_path).write_text(yaml.safe_dump(tasks), encoding="utf-8")

            env = {**os.environ, "PATH": str(root) + os.pathsep + os.environ["PATH"]}
            env.pop("ANSIBLE_PYTHON_INTERPRETER", None)
            env["ANSIBLE_CONFIG"] = str(root / "ansible.cfg")
            interpreter = sys.executable if explicit == "config" else "auto_silent"
            (root / "ansible.cfg").write_text(f"[defaults]\ninterpreter_python = {interpreter}\n", encoding="utf-8")
            variables = {
                "ansible_connection": "local",
                "ansible_become": False,
                # Keep discovery from silently using the host's /usr/bin/python3 before the install.
                "ansible_interpreter_python_fallback": [str(python), shutil.which("false")],
            }
            if old_python:
                variables["ansible_interpreter_python_fallback"].reverse()
            if explicit == "inventory":
                variables["ansible_python_interpreter"] = sys.executable
            elif explicit in ("group_vars", "host_vars"):
                directory = root / explicit
                directory.mkdir()
                filename = "all.yml" if explicit == "group_vars" else "fixture.yml"
                (directory / filename).write_text(
                    yaml.safe_dump({"ansible_python_interpreter": sys.executable}), encoding="utf-8",
                )
            elif explicit == "env":
                env["ANSIBLE_PYTHON_INTERPRETER"] = sys.executable
            elif release != "8.10":
                variables["ansible_interpreter_python_fallback"] = [sys.executable]

            connection = first_linux_play(product)["pre_tasks"][0]
            pre_tasks = [connection]
            if explicit:
                pre_tasks.append({"ansible.builtin.assert": {"that": ["setup_python_probe is skipped"]}})
            if "--check" in cli_args:
                pre_tasks.append({"ansible.builtin.assert": {"that": ["fixture_ping is skipped"]}})
            pre_tasks.append(connection)
            play = {"hosts": "all", "gather_facts": False, "pre_tasks": pre_tasks}
            if refuse_first:
                variables.update(self.refuse_first_connection(root))
                play["tasks"] = [{"ansible.builtin.setup": {"gather_subset": ["!all", "!min"]}}]
            inventory = {"all": {"hosts": {"fixture": variables}}}
            (root / "inventory.yml").write_text(yaml.safe_dump(inventory), encoding="utf-8")
            (root / "run.yml").write_text(yaml.safe_dump([play]), encoding="utf-8")
            result = subprocess.run(
                ["ansible-playbook", "-i", "inventory.yml", "run.yml", *cli_args], cwd=root, env=env,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=45,
            )
            if refuse_first:
                self.assertTrue((root / "ssh.refused").is_dir(), result.stdout)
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
        for options in (
            {"explicit": "inventory"}, {"explicit": "group_vars"}, {"explicit": "host_vars"},
            {"explicit": "env"}, {"explicit": "config"},
            {"cli_args": ("-e", f"ansible_python_interpreter={sys.executable}")}, {"release": "9.6"},
        ):
            with self.subTest(options=options):
                result, calls = self.run_connection(**options)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(calls, [])

    def test_missing_os_release_leaves_interpreter_discovery_to_ansible(self):
        result, calls = self.run_connection(release=None, banner=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(calls, [])

    def test_ssh_banner_does_not_change_python_selection(self):
        for installed in (False, True):
            with self.subTest(installed=installed):
                result, calls = self.run_connection(banner=True, old_python=True, installed=installed)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(calls, [] if installed else ["-y module enable python39", "-y install python39"])

    def test_check_mode_on_unprepared_host_skips_install_and_ping(self):
        result, calls = self.run_connection(cli_args=("--check",))
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(calls, [])

    def test_k3s_setup_preserves_the_working_interpreter_after_ping(self):
        # K3s runs the setup role again after connection.yml. Only exercise its OS query and binding.
        source = (ANSIBLE / "roles/setup/tasks/main.yml").read_text(encoding="utf-8")
        by_name = {task["name"]: task for task in yaml.safe_load(source)}
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            release = root / "os-release"
            detect = by_name["Detect OS family"]
            detect["raw"] = "echo 'SSH banner'\n" + detect["raw"].replace("/etc/os-release", str(release))
            play = {
                "hosts": "localhost", "gather_facts": False, "connection": "local",
                "vars": {"ansible_python_interpreter": sys.executable, "pywhich": {"stdout": "/wrong"}},
                "tasks": [
                    detect, by_name["Set OS facts"], by_name["Bind Ansible to the discovered interpreter"],
                    {"ansible.builtin.assert": {"that": [
                        "ansible_python_interpreter != '/wrong'", "_os_id == expected_id",
                    ]}},
                ],
            }
            for expected in ("", "rhel"):
                with self.subTest(expected=expected):
                    if expected:
                        release.write_text("ID=rhel\nVERSION_ID=8.10\n", encoding="utf-8")
                    play["vars"]["expected_id"] = expected
                    (root / "setup.yml").write_text(yaml.safe_dump([play]), encoding="utf-8")
                    result = subprocess.run(
                        ["ansible-playbook", "-i", "localhost,", "setup.yml"], cwd=root,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30,
                    )
                    self.assertEqual(result.returncode, 0, result.stdout)

    def test_usable_python_after_an_older_candidate_needs_no_install(self):
        result, calls = self.run_connection(old_python=True, installed=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(calls, [])

    def test_install_only_runs_during_setup(self):
        for product in ("k3s", "rke2"):
            with self.subTest(product=product):
                result, calls = self.run_connection(
                    product=product, cli_args=("--tags", "health", "--skip-tags", "setup"),
                    installed=True, old_python=True,
                )
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertIn("Wait for Ansible to become available", result.stdout)
                self.assertEqual(calls, [])

                result, calls = self.run_connection(product=product, cli_args=("--tags", "health"))
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("Run the setup phase", result.stdout)
                self.assertEqual(calls, [])

                result, calls = self.run_connection(product=product, cli_args=("--tags", "setup"))
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(calls, ["-y module enable python39", "-y install python39"])

    def test_skip_setup_retries_ssh_before_facts_without_installing(self):
        for product in ("k3s", "rke2"):
            for explicit in (None, "inventory"):
                with self.subTest(product=product, explicit=explicit):
                    result, calls = self.run_connection(
                        product=product, explicit=explicit, installed=True, old_python=True,
                        cli_args=("--skip-tags", "setup"), refuse_first=True,
                    )
                    self.assertEqual(result.returncode, 0, result.stdout)
                    self.assertEqual(calls, [])

    def test_extra_var_auto_uses_compatible_python(self):
        for mode, installed in (("auto", False), ("auto_silent", True)):
            with self.subTest(mode=mode, installed=installed):
                result, calls = self.run_connection(
                    old_python=True, installed=installed, cli_args=("-e", f"ansible_python_interpreter={mode}"),
                )
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(calls, [] if installed else ["-y module enable python39", "-y install python39"])
