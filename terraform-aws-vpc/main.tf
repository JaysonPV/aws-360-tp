terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws-region
}

# ---------------------------------------------------------------------------
# 1. VPC
# ---------------------------------------------------------------------------

resource "aws_vpc" "vpc" {
  cidr_block = var.vpc_cidr

  tags = {
    Name = "${var.vpc_name}-vpc"
  }
}

# ---------------------------------------------------------------------------
# 2. Subnets : un public et un privé dans chaque AZ
#
# cidrsubnet découpe le /16 du VPC en /20 (16 + 4 bits).
# Publics : blocs 0, 1...  Privés : blocs 8, 9...
# ---------------------------------------------------------------------------

resource "aws_subnet" "public" {
  for_each = toset(var.azs)

  vpc_id                  = aws_vpc.vpc.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, index(var.azs, each.value))
  availability_zone       = "${var.aws-region}${each.value}"
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.vpc_name}-public-${var.aws-region}${each.value}"
  }
}

resource "aws_subnet" "private" {
  for_each = toset(var.azs)

  vpc_id            = aws_vpc.vpc.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, index(var.azs, each.value) + 8)
  availability_zone = "${var.aws-region}${each.value}"

  tags = {
    Name = "${var.vpc_name}-private-${var.aws-region}${each.value}"
  }
}

# ---------------------------------------------------------------------------
# 3. Passerelles
# ---------------------------------------------------------------------------

# Une seule Internet Gateway par VPC.
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.vpc.id

  tags = {
    Name = "${var.vpc_name}-igw"
  }
}

# Une NAT Gateway a besoin d'une IP publique fixe (Elastic IP).
resource "aws_eip" "nat" {
  for_each = toset(var.azs)

  domain = "vpc"

  tags = {
    Name = "${var.vpc_name}-eip-nat-${var.aws-region}${each.value}"
  }
}

# Une NAT par AZ, placée dans le subnet PUBLIC de sa zone.
resource "aws_nat_gateway" "nat" {
  for_each = toset(var.azs)

  allocation_id = aws_eip.nat[each.value].id
  subnet_id     = aws_subnet.public[each.value].id

  tags = {
    Name = "${var.vpc_name}-nat-${var.aws-region}${each.value}"
  }

  # Aucune référence ne lie la NAT à l'IGW : on impose l'ordre à la main.
  depends_on = [aws_internet_gateway.igw]
}

# ---------------------------------------------------------------------------
# 4. Routage public : une table partagée, 0.0.0.0/0 -> Internet Gateway
# ---------------------------------------------------------------------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.vpc.id

  tags = {
    Name = "${var.vpc_name}-public"
  }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.igw.id
}

resource "aws_route_table_association" "public" {
  for_each = toset(var.azs)

  subnet_id      = aws_subnet.public[each.value].id
  route_table_id = aws_route_table.public.id
}

# ---------------------------------------------------------------------------
# 5. Routage privé : une table par AZ, 0.0.0.0/0 -> NAT de la même AZ
# ---------------------------------------------------------------------------

resource "aws_route_table" "private" {
  for_each = toset(var.azs)

  vpc_id = aws_vpc.vpc.id

  tags = {
    Name = "${var.vpc_name}-private-${var.aws-region}${each.value}"
  }
}

resource "aws_route" "private_nat" {
  for_each = toset(var.azs)

  route_table_id         = aws_route_table.private[each.value].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.nat[each.value].id
}

resource "aws_route_table_association" "private" {
  for_each = toset(var.azs)

  subnet_id      = aws_subnet.private[each.value].id
  route_table_id = aws_route_table.private[each.value].id
}
