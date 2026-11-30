#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="${PROJECT_DIR}/terraform"
ANSIBLE_DIR="${PROJECT_DIR}/ansible"
AWS_REGION="${AWS_REGION:-eu-north-1}"

usage() {
    echo "Usage: $0 {up|down|status}"
    exit 1
}

deploy_up() {
    echo "== AWS infrastructure provisioning (Terraform)... =="

    cd "${TERRAFORM_DIR}"
    terraform init -input=false
    terraform apply -auto-approve -input=false

    INSTANCE_ID=$(terraform output -raw instance_id)
    SSM_BUCKET=$(terraform output -raw ssm_bucket_name)
    PUBLIC_IP=$(terraform output -raw server_public_ip)

    echo "== Generating Ansible inventory.ini... =="

    cat << INV > "${ANSIBLE_DIR}/inventory.ini"
[webservers]
${INSTANCE_ID}

[webservers:vars]
ansible_connection=community.aws.aws_ssm
ansible_aws_ssm_region=${AWS_REGION}
ansible_aws_ssm_bucket_name=${SSM_BUCKET}
INV

    echo "== Waiting for SSM agent to become Online... =="
    for i in {1..24}; do
        STATUS=$(aws ssm describe-instance-information \
            --filters "Key=InstanceIds,Values=${INSTANCE_ID}" \
            --region "${AWS_REGION}" \
            --query "InstanceInformationList[0].PingStatus" \
            --output text 2>/dev/null || echo "Pending")

        if [ "${STATUS}" = "Online" ]; then
            echo "SSM agent is Online."
            break
        fi

        if [ "$i" -eq 24 ]; then
            echo "Error: SSM agent did not come online within 2 minutes."
            exit 1
        fi
        sleep 5
    done

    echo "== Configuring server and Docker deployment (Ansible)..."
    cd "${ANSIBLE_DIR}"
    ansible-playbook -i inventory.ini playbook.yml

    echo "== Deployment complete, application available on ${PUBLIC_IP}. =="
}

deploy_down() {
    echo "== Destroying AWS infrastructure... =="

    cd "${TERRAFORM_DIR}"
    terraform destroy -auto-approve -input=false
    rm -f "${ANSIBLE_DIR}/inventory.ini"

    echo "== Infrastructure destroyed and inventory cleared. =="
}

deploy_status() {
    cd "${TERRAFORM_DIR}"
    terraform state list || echo "No active resource."
}

case "${1:-}" in
    up)     deploy_up;;
    down)   deploy_down;;
    status) deploy_status;;
    *)      usage;;
esac
