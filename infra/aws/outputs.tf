output "instance_id" {
  description = "The proof instance."
  value       = aws_instance.proof.id
}

output "public_ip" {
  description = "The instance's public IPv4 address. It changes if the instance is replaced."
  value       = aws_instance.proof.public_ip
}

output "api_url" {
  description = "The production API through the instance's public port. It answers once setup has finished."
  value       = "http://${aws_instance.proof.public_ip}/forecast-api-api/weather/colombo"
}

output "shell" {
  description = "A shell on the instance through Session Manager. Then: sudo tail -f /var/log/kalaguna-setup.log"
  value       = "aws ssm start-session --region ${var.region} --target ${aws_instance.proof.id}"
}

output "port_forwards" {
  description = "Run each in its own terminal, then open the same local URLs as on the laptop."
  value = {
    for name, port in { portal = 8080, grafana = 11080, argo = 10081 } :
    name => "aws ssm start-session --region ${var.region} --target ${aws_instance.proof.id} --document-name AWS-StartPortForwardingSession --parameters portNumber=${port},localPortNumber=${port}"
  }
}

output "self_destruct" {
  description = "When the instance ends itself if terraform destroy is not run first."
  value       = "${var.lifetime_hours} hours after first boot the instance powers off, which terminates it and deletes its disk."
}
