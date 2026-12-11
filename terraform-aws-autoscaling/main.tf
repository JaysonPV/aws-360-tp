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
# Discovery : retrouve le VPC, les subnets et l'AMI déjà existants
# grâce à leur tag Name (créés par le projet terraform-aws-vpc).
# ---------------------------------------------------------------------------

module "discovery" {
  source = "github.com/Lowess/terraform-aws-discovery"

  aws_region = var.aws-region
  vpc_name   = var.vpc_name # le module ajoute lui-même "-vpc"

  # AMI v2 fabriquée par create-ami.sh : Ubuntu + nginx + site + Netdata.
  # "self" = une AMI de notre propre compte.
  ec2_ami_names  = ["restaurant-v2"]
  ec2_ami_owners = "self"
}

# ---------------------------------------------------------------------------
# 1. ALB : security group, load balancer, target group, listener
# ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  name        = "${var.app_name}-alb"
  description = "Entree HTTP publique vers ALB"
  vpc_id      = module.discovery.vpc_id

  tags = {
    Name = "${var.app_name}-alb"
  }
}

# Entrée : HTTP 80 depuis tout Internet.
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP depuis Internet"

  cidr_ipv4   = "0.0.0.0/0"
  ip_protocol = "tcp"
  from_port   = 80
  to_port     = 80
}

# Entrée : 8080 depuis tout Internet, pour le monitoring Netdata.
resource "aws_vpc_security_group_ingress_rule" "alb_netdata" {
  security_group_id = aws_security_group.alb.id
  description       = "Netdata depuis Internet"

  cidr_ipv4   = "0.0.0.0/0"
  ip_protocol = "tcp"
  from_port   = 8080
  to_port     = 8080
}

# Sortie : uniquement vers les instances de l'ASG, sur le port 8080 (site)...
resource "aws_vpc_security_group_egress_rule" "alb_to_targets" {
  security_group_id = aws_security_group.alb.id
  description       = "Vers les instances du groupe applicatif"

  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

# ... et sur le port 19999 (Netdata).
resource "aws_vpc_security_group_egress_rule" "alb_to_netdata" {
  security_group_id = aws_security_group.alb.id
  description       = "Vers Netdata des instances"

  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 19999
  to_port                      = 19999
}

resource "aws_lb" "public" {
  name               = "${var.app_name}-alb-public"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = module.discovery.public_subnets

  tags = {
    Name = "${var.app_name}-alb-public"
    Tier = "public"
  }
}

resource "aws_lb_target_group" "http" {
  name        = "${var.app_name}-alb-http"
  vpc_id      = module.discovery.vpc_id
  port        = 8080
  protocol    = "HTTP"
  target_type = "instance"

  # L'ALB appelle "/" sur chaque instance : 200 = saine.
  health_check {
    path    = "/"
    matcher = "200"
  }

  tags = {
    Name = "${var.app_name}-alb-http"
  }
}

# Ce qui arrive sur le port 80 de l'ALB part vers le target group.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.public.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.http.arn
  }
}

# Netdata écoute sur 19999 sur chaque instance.
resource "aws_lb_target_group" "netdata" {
  name        = "${var.app_name}-alb-netdata"
  vpc_id      = module.discovery.vpc_id
  port        = 19999
  protocol    = "HTTP"
  target_type = "instance"

  health_check {
    path    = "/"
    matcher = "200"
  }

  tags = {
    Name = "${var.app_name}-alb-netdata"
  }
}

# Ce qui arrive sur le port 8080 de l'ALB part vers Netdata.
resource "aws_lb_listener" "netdata" {
  load_balancer_arn = aws_lb.public.arn
  port              = 8080
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.netdata.arn
  }
}

# ---------------------------------------------------------------------------
# 2. ASG : security group, launch template, autoscaling group
# ---------------------------------------------------------------------------

resource "aws_security_group" "app" {
  name        = var.app_name
  description = "Instances servant la landing page, derriere ALB"
  vpc_id      = module.discovery.vpc_id

  tags = {
    Name = var.app_name
  }
}

# Entrée : seul l'ALB peut joindre les instances, sur le port 8080.
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id = aws_security_group.app.id
  description       = "Trafic applicatif depuis ALB"

  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

# Entrée : Netdata, toujours seulement depuis l'ALB.
resource "aws_vpc_security_group_ingress_rule" "app_netdata_from_alb" {
  security_group_id = aws_security_group.app.id
  description       = "Netdata depuis ALB"

  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 19999
  to_port                      = 19999
}

# Sortie : tout, pour les mises à jour éventuelles (via la NAT).
resource "aws_vpc_security_group_egress_rule" "app_outbound" {
  security_group_id = aws_security_group.app.id
  description       = "Sortie Internet via NAT"

  cidr_ipv4   = "0.0.0.0/0"
  ip_protocol = "-1"
}

# Le "moule" des instances : AMI, taille, security group.
# Pas de user-data : l'AMI v2 contient déjà nginx, le site et Netdata,
# qui démarrent tout seuls avec la machine.
resource "aws_launch_template" "app" {
  name_prefix   = "${var.app_name}-lt-"
  image_id      = one(module.discovery.images_id)
  instance_type = "t3.micro"

  vpc_security_group_ids = [aws_security_group.app.id]

  # CPU envoyé à CloudWatch chaque minute (au lieu de 5) : nos alarmes
  # raisonnent par périodes de 60 s.
  monitoring {
    enabled = true
  }
}

resource "aws_autoscaling_group" "app" {
  name = "${var.app_name}-asg"

  # Limites imposées par le README (quotas AWS Educate).
  min_size = 1
  max_size = 2

  # Les subnets PRIVÉS : les instances ne sont pas joignables depuis Internet.
  vpc_zone_identifier = module.discovery.private_subnets

  # L'ASG inscrit lui-même ses instances dans les deux target groups.
  target_group_arns = [
    aws_lb_target_group.http.arn,
    aws_lb_target_group.netdata.arn,
  ]

  # Remplace une instance si l'ALB la juge malade (nginx tombé),
  # en lui laissant 5 min pour s'installer au démarrage.
  health_check_type         = "ELB"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  tag {
    key                 = "Name"
    value               = var.app_name
    propagate_at_launch = true
  }
}

# ---------------------------------------------------------------------------
# 3. Scaling : une alarme CloudWatch déclenche une politique de l'ASG
#
# Métrique : CPU moyen des instances du groupe.
# ---------------------------------------------------------------------------

resource "aws_autoscaling_policy" "scale_out" {
  name                   = "${var.app_name}-scale-out"
  autoscaling_group_name = aws_autoscaling_group.app.name
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = 1
}

resource "aws_autoscaling_policy" "scale_in" {
  name                   = "${var.app_name}-scale-in"
  autoscaling_group_name = aws_autoscaling_group.app.name
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = -1
}

# CPU >= 20 % pendant 2 minutes -> +1 instance.
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${var.app_name}-cpu-high"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 20

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.scale_out.arn]
}

# CPU <= 10 % pendant 2 minutes -> -1 instance (jamais sous min_size).
resource "aws_cloudwatch_metric_alarm" "cpu_low" {
  alarm_name          = "${var.app_name}-cpu-low"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "LessThanOrEqualToThreshold"
  threshold           = 10

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.scale_in.arn]
}
