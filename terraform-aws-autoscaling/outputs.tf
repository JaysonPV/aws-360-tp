output "alb_url" {
  value = "http://${aws_lb.public.dns_name}"
}

output "netdata_url" {
  value = "http://${aws_lb.public.dns_name}:8080"
}
