#!/usr/bin/env bash

set -euo pipefail

######################################################################
# Variable definition
######################################################################

AWS_REGION="us-east-1"

# Ubuntu 24.04, publiée par Canonical : la procédure du site l'exige.
BASE_AMI_NAME_PATTERN="ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"
BASE_AMI_OWNER="099720109477"

# Nom cherché par le module discovery dans terraform-aws-autoscaling.
AMI_NAME="restaurant-v2"

INSTANCE_TYPE="t3.micro"

# Subnet public du VPC du TP : la machine de construction doit sortir sur
# Internet pour apt-get et GitHub.
SUBNET_NAME="insset-ccm-public-us-east-1a"

export AWS_DEFAULT_REGION="${AWS_REGION}"

######################################################################
# Script exécuté au démarrage de la machine de construction
#
# Installe le site (procédure restaurant-landingpage) et Netdata, puis
# éteint la machine : l'arrêt signale que l'installation est finie.
######################################################################

USER_DATA=$(cat <<'EOF'
#!/bin/bash
set -e
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y nginx netdata

# Site : nginx sur 8080, archive de la release dans /var/www/html
sed -i --follow-symlinks 's/80 default_server/8080 default_server/' /etc/nginx/sites-enabled/default
curl -L https://github.com/Lowess/restaurant-landingpage/archive/v1.0.0.tar.gz --output web.tar.gz
tar xzf web.tar.gz --strip 1 -C /var/www/html
rm -f web.tar.gz

# Netdata : le paquet Ubuntu n'écoute que sur 127.0.0.1, l'ALB ne
# pourrait pas le joindre. On l'ouvre sur toutes les interfaces.
sed -i 's/bind socket to IP = 127.0.0.1/bind socket to IP = 0.0.0.0/' /etc/netdata/netdata.conf

poweroff
EOF
)

######################################################################
# Get the base AMI Id
######################################################################

echo "Getting base AMI Id..."

BASE_AMI_ID=$(aws ec2 describe-images \
  --owners "${BASE_AMI_OWNER}" \
  --filters "Name=name,Values=${BASE_AMI_NAME_PATTERN}" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --output text)

echo "Got base AMI Id: ${BASE_AMI_ID}"

######################################################################
# Get the Subnet Id
######################################################################

echo "Getting Subnet Id..."

SUBNET_ID=$(aws ec2 describe-subnets \
  --filters "Name=tag:Name,Values=${SUBNET_NAME}" \
  --query 'Subnets[0].SubnetId' \
  --output text)

echo "Got Subnet Id: ${SUBNET_ID}"

######################################################################
# Start the build instance and wait for the install to finish
######################################################################

echo "Starting build instance..."

INSTANCE_ID=$(aws ec2 run-instances \
  --image-id "${BASE_AMI_ID}" \
  --instance-type "${INSTANCE_TYPE}" \
  --subnet-id "${SUBNET_ID}" \
  --user-data "${USER_DATA}" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${AMI_NAME}-builder}]" \
  --query 'Instances[0].InstanceId' \
  --output text)

# « wait instance-stopped » échoue si la machine est encore « pending » :
# on attend d'abord qu'elle tourne.
aws ec2 wait instance-running --instance-ids "${INSTANCE_ID}"

echo "Instance ${INSTANCE_ID} is installing, waiting for it to power off..."

aws ec2 wait instance-stopped --instance-ids "${INSTANCE_ID}"

######################################################################
# Create the AMI from the stopped instance, then delete the instance
######################################################################

echo "Creating AMI ${AMI_NAME}..."

AMI_ID=$(aws ec2 create-image \
  --instance-id "${INSTANCE_ID}" \
  --name "${AMI_NAME}" \
  --query 'ImageId' \
  --output text)

aws ec2 wait image-available --image-ids "${AMI_ID}"

aws ec2 terminate-instances --instance-ids "${INSTANCE_ID}" > /dev/null

echo "AMI ready: ${AMI_NAME} (${AMI_ID})"
