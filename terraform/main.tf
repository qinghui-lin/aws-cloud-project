terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "eu-north-1"
}

# === Session Systems Manager ===

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

# Bucket S3 temporaire requis par le plugin Ansible aws_ssm
resource "aws_s3_bucket" "ansible_ssm" {
  #checkov:skip=CKV_AWS_18:Bucket éphémère Ansible SSM, pas de bucket de logs requis
  #checkov:skip=CKV_AWS_144:Fichiers temporaires SSM sans besoin de replication inter-regions
  #checkov:skip=CKV_AWS_145:Chiffrement SSE-S3 suffisant pour des scripts temporaires, KMS nécessite un abonnement
  #checkov:skip=CKV2_AWS_62:Aucun traitement événementiel requis
  bucket        = "ansible-ssm-${random_id.bucket_suffix.hex}" # Suffixe random pour l'unicité du nom
  force_destroy = true # Permet à Terraform de supprimer le bucket même s'il reste un fichier
}

resource "aws_s3_bucket_public_access_block" "ansible_ssm" {
  bucket = aws_s3_bucket.ansible_ssm.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "ansible_ssm" {
  bucket = aws_s3_bucket.ansible_ssm.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "ansible_ssm" {
  bucket     = aws_s3_bucket.ansible_ssm.id
  depends_on = [aws_s3_bucket_versioning.ansible_ssm]

  rule {
    id     = "purge-temp-ssm-files"
    status = "Enabled"

    filter {}

    expiration {
      days = 1
    }

    noncurrent_version_expiration {
      noncurrent_days = 1
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# Rôle IAM de l'instance EC2
resource "aws_iam_role" "ec2_ssm_role" {
  name = "ec2-ssm-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

# Rattachement du rôle de l'instance EC2 à la politique existante pour Session Manager
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_ssm_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Nouvelle politique rattachée au rôle de l'instance EC2 :
# autorisation minimale sur le bucket S3 temporaire d'Ansible
resource "aws_iam_role_policy" "ssm_s3_access" {
  name = "ssm-s3-transfer"
  role = aws_iam_role.ec2_ssm_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket"]
      Resource = [aws_s3_bucket.ansible_ssm.arn, "${aws_s3_bucket.ansible_ssm.arn}/*"]
    }]
  })
}

# Profile IAM pour l'instance EC2
resource "aws_iam_instance_profile" "ec2_ssm_profile" {
  name = "ec2-ssm-profile"
  role = aws_iam_role.ec2_ssm_role.name
}

# === VPC et Réseau ===

resource "aws_vpc" "main" {
  #checkov:skip=CKV2_AWS_11:VPC Flow Logs désactivés pour éviter les coûts CloudWatch/S3 hors Free Tier
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "my-vpc", Project = "DevOps" }
}

resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id
}

resource "aws_subnet" "public" {
  #checkov:skip=CKV_AWS_130:Attribution automatique d'IP publique requise pour l'accès SSH Ansible et l'exposition web
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  map_public_ip_on_launch = true
  availability_zone       = "eu-north-1a"
  tags                    = { Name = "my-public-subnet" }
}

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }
}

resource "aws_route_table_association" "public_assoc" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public_rt.id
}

# === Security Group (port 80) ===

resource "aws_security_group" "web_sg" {
  #checkov:skip=CKV_AWS_260:Port HTTP 80 ouvert au public pour exposer l'application web Nginx
  #checkov:skip=CKV_AWS_382:Trafic sortant requis pour les mises à jour apt et le téléchargement des images Docker
  name        = "my-web-sg"
  vpc_id      = aws_vpc.main.id
  description = "Security group for DevOps web server allowing SSH and HTTP"

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow HTTP inbound traffic for Nginx web server"
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic for package updates and Docker pulls"
  }
}

# === AMI (Amazon Machine Image) Ubuntu 24.04 ===

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

# === Instance EC2 Free Tier ===

resource "aws_instance" "web" {
  #checkov:skip=CKV_AWS_126:Detailed monitoring désactivé pour rester dans les limites du AWS Free Tier
  #checkov:skip=CKV2_AWS_41:Aucun rôle IAM requis car l'instance n'interagit pas avec d'autres services AWS
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.small"
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web_sg.id]
  ebs_optimized          = true
  iam_instance_profile = aws_iam_instance_profile.ec2_ssm_profile.name

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted = true
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = { Name = "WebServer", Project = "DevOps" }
}

# Affichage de l'IP publique du site
output "server_public_ip" {
  value = aws_instance.web.public_ip
}
# Affichage de l'id de l'instance EC2
output "instance_id" {
  value = aws_instance.web.id
# Affichage du nom du bucket S3 temporaire
}
output "ssm_bucket_name" {
  value = aws_s3_bucket.ansible_ssm.bucket
}