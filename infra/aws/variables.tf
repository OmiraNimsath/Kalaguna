variable "region" {
  description = "AWS region for the proof."
  type        = string
  default     = "ap-south-1"
}

variable "instance_type" {
  description = "EC2 instance type. OpenRiti with its build and observability planes needs about 4 vCPUs and 16 GiB."
  type        = string
  default     = "t3a.xlarge"
}

variable "root_volume_gb" {
  description = "Size of the instance's only disk, in GB. It is deleted with the instance."
  type        = number
  default     = 50

  validation {
    condition     = var.root_volume_gb >= 30 && var.root_volume_gb <= 100
    error_message = "root_volume_gb must be from 30 to 100. OpenRiti's images alone take about 15 GB."
  }
}

variable "lifetime_hours" {
  description = "Hours after first boot when the instance powers itself off, which terminates it."
  type        = number
  default     = 8

  validation {
    condition     = var.lifetime_hours >= 1 && var.lifetime_hours <= 8 && floor(var.lifetime_hours) == var.lifetime_hours
    error_message = "lifetime_hours must be a whole number from 1 to 8."
  }
}

variable "repo_url" {
  description = "Git repository the instance sets itself up from. It must be public: the instance has no Git credentials."
  type        = string
  default     = "https://github.com/OmiraNimsath/Kalaguna.git"

  # The value is written into the instance's user data, a shell script.
  validation {
    condition     = can(regex("^https://[A-Za-z0-9./_-]+$", var.repo_url))
    error_message = "repo_url must be an https URL made of letters, digits and . / _ -"
  }
}

variable "git_ref" {
  description = "Branch or tag of the repository to set up from."
  type        = string
  default     = "develop"

  validation {
    condition     = can(regex("^[A-Za-z0-9._/-]+$", var.git_ref))
    error_message = "git_ref must be a branch or tag name made of letters, digits and . _ / -"
  }
}

variable "api_allowed_cidrs" {
  description = "IPv4 ranges that may reach the public API on port 80. The default lets anyone, which is the point of a public API; narrow it to test privately first."
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.api_allowed_cidrs) > 0 && alltrue([for cidr in var.api_allowed_cidrs : can(cidrhost(cidr, 0))])
    error_message = "api_allowed_cidrs must hold at least one IPv4 range in CIDR form, such as 203.0.113.7/32."
  }
}
