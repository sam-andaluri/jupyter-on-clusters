# GPU JupyterLab Setup

This script sets up JupyterLab on the controller and creates remote GPU kernels that launch over SSH.

## Commands

Show help:

```bash
./bootstrap-jupyterlab.sh --help
```

## 1. Setup

Run the interactive setup and save the config:

```bash
./bootstrap-jupyterlab.sh setup
```

Then install or refresh JupyterLab, the base controller environment, the default GPU kernels, and the systemd service:

```bash
./bootstrap-jupyterlab.sh controller
```

## 2. Add Project GPU Kernels

For a project with its own venv at `<project-dir>/.venv`, add one remote kernelspec per configured GPU host:

```bash
./bootstrap-jupyterlab.sh add-project-kernels /home/ubuntu/notebook/project-5
```

Optional custom display name:

```bash
./bootstrap-jupyterlab.sh add-project-kernels /home/ubuntu/notebook/project-5 --name project-5
```

This creates kernels like:

- `project-5 (gpu-828)`
- `project-5 (gpu-973)`

## Jupyter Usage

In JupyterLab, select the project-specific GPU kernel you want, for example:

- `project-5 (gpu-828)`
- `project-5 (gpu-973)`

Each kernelspec selects both:

- the remote host
- the Python executable for that project on that host

## Port Forwarding From Your Mac

If your SSH config already has a host alias for the controller:

```bash
ssh -N -L 8888:127.0.0.1:8888 <controller-host-alias>
```

Then open:

```text
http://localhost:8888/lab
```
