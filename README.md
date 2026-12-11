# STONE$ — Multi-Host Apache Deployment on AWS

Deploy a styled static website to four Amazon Linux EC2 instances across two VPCs using Ansible, Git, and a Bash health-check script.

Apache serves the site from `/var/www/html/stone/` on every instance. Ansible deploys the same HTML, CSS, and assets from a Git checkout on the controller. A Bash script checks the live page. If a deployed file differs from the source, rerunning the playbook restores it.

## Contents

- [Architecture](#architecture)
- [Prerequisites](#prerequisites)
- [Repository Structure](#repository-structure)
- [Quick Start](#quick-start)
- [Recovery Workflow](#recovery-workflow)
- [Publishing Permissions](#publishing-permissions-linux2)
- [Verified Results](#verified-results)
- [Troubleshooting](#troubleshooting)
- [Credits](#credits)

## Architecture

| Instance | Role |
| --- | --- |
| `Linux` | Ansible controller **and** Apache web server. Ansible deploys to this host locally. |
| `Linux1` | Apache web server in the same VPC and subnet as `Linux`. Ansible connects over private SSH. |
| `Linux2` | Apache web server in the same subnet. Ansible connects and publishes through a dedicated deployment account. |
| `Linux3` | Apache web server in a public subnet in a separate VPC. Ansible connects over private SSH through VPC peering. |

```mermaid
flowchart LR
    repo["GitHub<br>Website, playbooks, and health check"]
    browser["Laptop browser"]

    subgraph first["Default VPC · Shared subnet"]
        linux["Linux<br>Ansible controller and Apache"]
        linux1["Linux1<br>Apache"]
        linux2["Linux2<br>Apache · Dedicated deployment account"]
        linux -->|"Local deployment"| linux
        linux -->|"SSH · private IPv4"| linux1
        linux -->|"SSH · private IPv4"| linux2
    end

    subgraph second["Separate VPC · Public subnet"]
        linux3["Linux3<br>Apache"]
    end

    repo -->|"Git checkout"| linux
    linux -->|"SSH · private IPv4 · VPC peering"| linux3
    browser -->|"HTTP · public IPv4"| linux
    browser -->|"HTTP · public IPv4"| linux1
    browser -->|"HTTP · public IPv4"| linux2
    browser -->|"HTTP · public IPv4"| linux3
```

### Networking (Linux3)

The controller opens an SSH connection to `Linux3` over TCP 22 using its **private** IPv4 address. Each side needs a route so the traffic and its replies can cross the peering connection.

| Route table | Destination | Target |
| --- | --- | --- |
| Controller subnet | Linux3 subnet CIDR | VPC peering connection |
| Linux3 subnet | Linux private IPv4 (`/32`) | Same VPC peering connection |
| Linux3 subnet | `0.0.0.0/0` | Internet gateway |

The Linux3 security group allows TCP 22 from the controller’s private IPv4 address and TCP 80 from `0.0.0.0/0` for the browser demo. The browser requests `/stone/` on each server’s public IPv4 address. The health check uses `localhost` on each server and tests Apache from inside that server.

## Prerequisites

- Four Amazon Linux EC2 instances with the network layout and routes shown above.
- Git, Ansible, and an SSH client on the controller. The managed instances need Python for Ansible modules and `curl` for the health check.
- Key-based SSH access from the controller to the remote servers and sudo access for system tasks.
- Public IPv4 addresses and inbound TCP 80 access for the browser checks.

The Apache role installs `httpd`, starts the service, and enables it at boot. The site role creates the publishing account and deploys the website files.

## Repository Structure

```text
.
├── .gitignore
├── README.md
├── ansible/
│   ├── ansible.cfg
│   ├── inventory/
│   │   └── hosts.example.yml
│   ├── playbooks/
│   │   ├── bootstrap-publisher.yml
│   │   └── deploy-stone.yml
│   └── roles/
│       ├── apache/tasks/main.yml
│       └── stone_site/tasks/main.yml
├── scripts/
│   └── health-check.sh
└── site/
    ├── index.html
    ├── styles.css
    └── assets/
```

## Quick Start

### 1. Clone the repository

On the Ansible controller, substitute your repository’s clone URL.

```bash
git clone YOUR_REPOSITORY_URL stone-site
cd stone-site
```

### 2. Configure inventory

```bash
cp ansible/inventory/hosts.example.yml ansible/inventory/hosts.yml
```

In `hosts.yml`, keep `linux` on a local connection. Set the private IPv4 address, SSH login, and controller-side private key path for each remote host. Set `stone_publish_user` on all four hosts, including the controller. Use the local account on `linux` and the existing deployment path on `linux1` and `linux3`. For `linux2`, follow [Publishing Permissions](#publishing-permissions-linux2) to bootstrap and switch to a dedicated login.

Keep the filled-in inventory and private keys outside Git.

### 3. Run the deployment

```bash
cd ansible
ansible-inventory --graph
ansible webservers -m ping -e '{"ansible_become": false}'
ansible-playbook playbooks/deploy-stone.yml -K
```

Run the remaining Ansible commands from `ansible/` so they use the project configuration. `-K` prompts for a sudo password, which the controller’s local account needed in the lab. Omit it if every account used for deployment has passwordless sudo. The deployment should finish with `failed=0` and `unreachable=0` on all four hosts.

### 4. Health check

```bash
ansible webservers -m script -a ../scripts/health-check.sh -e '{"ansible_become": false}'
```

The script runs on each host. It requests `http://localhost/stone/`, checks for HTTP 200, then looks for the exact `<title>STONE$ | Test automation</title>` in the response.

| Exit code | Meaning |
| --- | --- |
| `0` | HTTP 200 and the expected title. The script prints `PASS`. |
| `1` | The page responded with HTTP 200, but the expected title was missing. |
| `2` | The HTTP status check failed. |

### 5. Browser verification

Open `http://PUBLIC_IP/stone/` for each instance. Check that the styled page loads with its images. This exercises the connection from your laptop and the browser’s requests for the page and its assets.

## Recovery Workflow

Run this controlled test on a lab host. The example uses `Linux2`, where the SSH account owns the deployed page. Change the live file at `/var/www/html/stone/index.html` and leave the source in `site/index.html` intact. The deployed file now has **configuration drift**. Its content differs from the version Ansible is supposed to deploy.

```mermaid
flowchart LR
    change["Change the live page title"] --> fail["Health check<br>HTTP 200 · FAIL"]
    fail --> restore["Rerun Ansible<br>Restore HTML from the Git checkout"]
    restore --> pass["Health check<br>HTTP 200 · PASS"]
```

```bash
ansible linux2 -m command \
  -a "sed -i 's|<title>.*</title>|<title>Drift test</title>|' /var/www/html/stone/index.html" \
  -e '{"ansible_become": false}'
ansible linux2 -m script -a ../scripts/health-check.sh -e '{"ansible_become": false}'
# Expected failure at this point. Continue by restoring the file.
ansible-playbook playbooks/deploy-stone.yml --limit linux2
ansible linux2 -m script -a ../scripts/health-check.sh -e '{"ansible_become": false}'
```

The first check reported HTTP 200 and returned exit code `1`. The copy task reported `changed` during recovery, and the final check reported HTTP 200 and `PASS`. The same playbook can restore managed site files on any inventory host.

## Publishing Permissions (Linux2)

Linux2 uses a **dedicated deployment account** with its own SSH key. That account owns the site directory and publishes its files as itself. It uses passwordless sudo for system tasks such as installing Apache. The initial `ec2-user` account was used to set up the publisher. Its sudo access was removed after the replacement login was verified.

```mermaid
flowchart LR
    initial["Initial SSH login<br>ec2-user"] --> setup["Bootstrap the publisher<br>Account, public key, and sudo policy"]
    setup --> verify["Verify publisher SSH login and sudo"]
    verify --> switch["Switch Ansible inventory<br>to the publisher"]
    switch --> remove["Remove ec2-user sudo access"]
```

On the controller, create the publisher’s key pair before running the bootstrap. Use the public-key path the bootstrap playbook expects, `~/.ssh/stone2.pub` in the lab. Keep the corresponding private key on the controller. With `linux2` still configured for the initial `ec2-user` SSH login, run:

```bash
ansible-playbook playbooks/bootstrap-publisher.yml --limit linux2
```

If the new key has a passphrase, load it into an SSH agent. Verify that the publisher can log in and that `sudo -n whoami` returns `root`. Then update `linux2` in the inventory to use the publisher and its key. The lab handover removed the direct cloud-init sudo rule for `ec2-user` and took that account out of the `wheel` group. From an authorized admin shell on Linux2, verify that `ec2-user` has no effective sudo access.

```bash
sudo -l -U ec2-user
```

## Verified Results

| Check | Result |
| --- | --- |
| Deployment | All four hosts reported `failed=0` and `unreachable=0`. |
| Scripted health check | All four hosts returned HTTP 200 and `PASS`. |
| Browser access | The styled site loaded at `/stone/` through each instance’s public IPv4 address. |
| Cross-VPC connectivity | The controller connected to Linux3 over SSH using its private IPv4 address through VPC peering. |
| Repeatability | A clean Linux2 rerun reported `changed=0`. |
| Recovery | The wrong title caused a health-check failure. Redeployment restored the file and the check passed. |
| Publishing permissions | The dedicated account owned the Linux2 site files. `ec2-user` had no sudo access on Linux2. |

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Ansible waits on the first SSH connection | Connect once from the controller and verify the host fingerprint before accepting it. |
| Linux3 times out over private SSH | Check the forward and return peering routes and Linux3’s inbound TCP 22 rule. |
| Ansible cannot find the inventory or the roles | Run from `ansible/` and check for `inventory/hosts.yml`. Use `ansible-inventory --graph` to confirm the four hosts. |
| Ansible reports a missing publisher or a copy-permission error | Confirm `stone_publish_user` is set for the host. Check the deployment directory’s ownership and the privileges of the account doing the copy. |
| The health check reports a bad interpreter | Check that `scripts/health-check.sh` starts with `#!/bin/bash`. |
| Git pull succeeds, but the live site still shows the old version | Rerun the deployment. Apache serves `/var/www/html/stone/`, and Git updates the checkout. |
| The local check passes, but the laptop browser times out | Check the server’s public IPv4, subnet route to the internet gateway, and inbound TCP 80 rule. |

## Credits

The site adapts material and figures from [DORA’s Test automation capability](https://dora.dev/capabilities/test-automation/).

