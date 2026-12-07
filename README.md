# Automated Web Application Deployment on AWS EC2 and K3s (Terraform, Ansible, GitHub Actions)

Infrastructure as Code (IaC), AWS Systems Manager (SSM) configuration management, and a DevSecOps CI/CD pipeline deploying a containerized web application onto a lightweight Kubernetes (K3s) cluster hosted on AWS.

---

## Architecture

![Project Architecture](docs/architecture.svg)

### Key Architectural Highlights

* **AWS Provisioning (Terraform):** Deploys a dedicated VPC (`10.0.0.0/16`), a public subnet (`10.0.1.0/24` in `eu-north-1a`), an Internet Gateway, a Security Group (inbound HTTP port `80` only), and an Ubuntu 24.04 EC2 instance (`t3.small`) with an encrypted EBS volume (`gp3`) and enforced IMDSv2.
* **AWS Systems Manager (SSM) & IAM:** Uses **AWS Systems Manager (SSM)** over an encrypted tunnel and an ephemeral S3 staging bucket (`ansible-ssm-*`, 24-hour lifecycle expiration) to configure and manage the EC2 instance securely, authorized via a dedicated IAM instance profile (`ec2-ssm-role`).
* **Orchestration & OS Security (Ansible & K3s):** Configures **UFW** firewall rules (port `80` and internal K3s pod/service CIDRs `10.42.0.0/16` and `10.43.0.0/16`), installs Docker and K3s, builds the application image locally, imports it into `containerd`, and applies Kubernetes manifests (`Deployment` and `Service`).
* **DevSecOps Pipeline (GitHub Actions):**
  * **CI:** Terraform formatting and validation (`fmt`, `validate`), IaC security scanning (Checkov), Ansible linting (ansible-lint), Dockerfile vulnerability/misconfiguration scanning (Trivy), and Bash static analysis (ShellCheck).
  * **CD:** Dynamically discovers the running EC2 instance and staging S3 bucket via AWS CLI, then deploys updates to K3s over Ansible SSM.

---

## Repository Structure

```text
.
├── .github/workflows/
│   └── pipeline.yml        # CI/CD
├── ansible/
│   ├── playbook.yml        # Docker, UFW, K3s provisioning and app deployment
│   └── requirements.yml    # Required Ansible collections (community.general)
├── app/
│   ├── Dockerfile          # Lightweight Nginx web application image
│   └── index.html          # Static page served by the cluster
├── docs/
│   └── architecture.svg    # Architecture
├── k8s/
│   └── webapp.yml          # Kubernetes manifests (Deployment, Service)
├── terraform/
│   └── main.tf             # AWS infrastructure (VPC, EC2, IAM, S3 SSM)
└── deploy.sh               # Local orchestration wrapper script (up / down)
```

## Continuous Deployment via GitHub Actions

The workflow in `.github/workflows/pipeline.yml` runs automatically on every `push` or `pull_request` to `main`:

1. **Terraform Security Check**: Runs `terraform fmt`, `terraform validate`, and Checkov IaC security scanning.
2. **Configuration and Script Scan**: Runs `ansible-lint`, Trivy container config scanning on `app/`, and ShellCheck on `deploy.sh`.
3. **Continuous Deployment**: Discovers the active EC2 instance (`WebServer`) and staging S3 bucket (`ansible-ssm-*`), then deploys application updates to K3s via Ansible SSM.

---

## Prerequisites

### Local CLI Tools (Ubuntu / Debian / WSL)

* **AWS CLI v2 & Terraform:** Follow the official installation guides for [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) and [Terraform](https://developer.hashicorp.com/terraform/install) (`>= 1.6`).
* **Ansible & Boto3 (Python virtual environment):**

  ```bash
  python3 -m venv .venv
  source .venv/bin/activate
  pip install ansible boto3 botocore
  ansible-galaxy collection install -r ansible/requirements.yml
  ansible-galaxy collection install community.aws
  ```

* **AWS Session Manager Plugin:**

  ```bash
  curl "https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb" -o "session-manager-plugin.deb"
  sudo dpkg -i session-manager-plugin.deb
  rm -f session-manager-plugin.deb
  ```

### AWS and GitHub Configuration

* **AWS Credentials:** Configure your local profile (`aws configure`) with permissions for EC2, VPC, IAM, S3, and SSM in `eu-north-1`.
* **GitHub Actions Secrets & Variables:**
  * *Secrets:* `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`
  * *Variable:* `AWS_REGION` (`eu-north-1`)

---

## Usage

### Provision Infrastructure and Deploy Application (`up`)

```bash
chmod +x deploy.sh
./deploy.sh up
```

Provisions the AWS resources via Terraform, waits for the EC2 instance to register with SSM, and runs the Ansible playbook via SSM to set up K3s and start the application. The server's public IP is printed upon completion (`http://<server_public_ip>`).

### Tear Down Infrastructure (`down`)

```bash
./deploy.sh down
```

Destroys all provisioned AWS resources (EC2 instance, VPC, IAM roles/policies, and temporary S3 bucket).
