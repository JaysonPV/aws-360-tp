#!/usr/bin/env bash

set -euo pipefail

######################################################################
# Variable definition
######################################################################

AWS_REGION="us-east-1"

# Amazon Linux 2023, x86_64. Published by Amazon (owner alias "amazon").
EC2_AMI_NAME_PATTERN="al2023-ami-2023.*-x86_64"
EC2_AMI_OWNER="amazon"

EC2_INSTANCE_TYPE="t3.micro"
EC2_KEY_NAME="vockey"
EC2_SG_NAME="ssh"
EC2_INSTANCE_NAME="tp-ec2-cli"

# The AWS CLI prints the literal string "None" when a --query matches
# nothing, which would silently poison every later command.
require_value() {
  local label="$1"
  local value="$2"
  if [[ -z "${value}" || "${value}" == "None" ]]; then
    echo "ERROR: ${label} not found (got: '${value}')" >&2
    exit 1
  fi
}

export AWS_DEFAULT_REGION="${AWS_REGION}"

######################################################################
# Get the AMI_ID
######################################################################

echo "Getting AMI Id..."

EC2_AMI_ID=$(aws ec2 describe-images \
  --owners "${EC2_AMI_OWNER}" \
  --filters "Name=name,Values=${EC2_AMI_NAME_PATTERN}" \
            "Name=state,Values=available" \
            "Name=architecture,Values=x86_64" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --output text)

require_value "AMI Id" "${EC2_AMI_ID}"

echo "Got AMI Id: ${EC2_AMI_ID}"

######################################################################
# Get the VPC Id
######################################################################

echo "Getting VPC Id..."

EC2_VPC_ID=$(aws ec2 describe-vpcs \
  --filters "Name=isDefault,Values=true" \
  --query 'Vpcs[0].VpcId' \
  --output text)

require_value "VPC Id" "${EC2_VPC_ID}"

echo "Got VPC Id: ${EC2_VPC_ID}"

######################################################################
# Get the Subnet Id within the VPC
######################################################################

echo "Getting Subnet Id..."

# A subnet that auto-assigns a public IP, so the instance is reachable
# over SSH without allocating an Elastic IP. Sorted by AZ to stay stable
# across runs.
EC2_SUBNET_ID=$(aws ec2 describe-subnets \
  --filters "Name=vpc-id,Values=${EC2_VPC_ID}" \
  --query 'sort_by(Subnets[?MapPublicIpOnLaunch], &AvailabilityZone)[0].SubnetId' \
  --output text)

require_value "Subnet Id" "${EC2_SUBNET_ID}"

echo "Got Subnet Id: ${EC2_SUBNET_ID}"

######################################################################
# Get the Security groups Id
######################################################################

echo "Getting Security Group Id..."

EC2_SG_ID=$(aws ec2 describe-security-groups \
  --filters "Name=vpc-id,Values=${EC2_VPC_ID}" \
            "Name=group-name,Values=${EC2_SG_NAME}" \
  --query 'SecurityGroups[0].GroupId' \
  --output text)

require_value "Security Group Id '${EC2_SG_NAME}'" "${EC2_SG_ID}"

echo "Got Security Group Id: ${EC2_SG_ID}"

######################################################################
### Provision EC2 Server
######################################################################

echo "Provisioning EC2 instance..."

EC2_INSTANCE_ID=$(aws ec2 run-instances \
  --image-id "${EC2_AMI_ID}" \
  --instance-type "${EC2_INSTANCE_TYPE}" \
  --key-name "${EC2_KEY_NAME}" \
  --subnet-id "${EC2_SUBNET_ID}" \
  --security-group-ids "${EC2_SG_ID}" \
  --count 1 \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${EC2_INSTANCE_NAME}}]" \
  --query 'Instances[0].InstanceId' \
  --output text)

require_value "Instance Id" "${EC2_INSTANCE_ID}"

echo "Instance ${EC2_INSTANCE_ID} launched, waiting for it to run..."

aws ec2 wait instance-running --instance-ids "${EC2_INSTANCE_ID}"

EC2_PROVISION=$(aws ec2 describe-instances \
  --instance-ids "${EC2_INSTANCE_ID}" \
  --query 'Reservations[0].Instances[0].{Id:InstanceId,Type:InstanceType,State:State.Name,AZ:Placement.AvailabilityZone,PublicIp:PublicIpAddress,PrivateIp:PrivateIpAddress}' \
  --output table)

echo "Ec2 Instance ready, here are the details:"
echo "${EC2_PROVISION}"
