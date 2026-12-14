variable "region" {
  description = "AWS region of the proof, its state bucket and its instance."
  type        = string
  default     = "ap-south-1"
}

variable "github_repository" {
  description = "The repository whose workflows may assume the roles, as owner/name, exactly as GitHub writes it."
  type        = string
  default     = "OmiraNimsath/Kalaguna"

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name."
  }
}

variable "github_owner_id" {
  description = "The repository owner's numeric ID (gh api users/OWNER --jq .id)."
  type        = number
  default     = 176001150
}

variable "github_repository_id" {
  description = "The repository's numeric ID (gh api repos/OWNER/NAME --jq .id). Unlike the name, it can never be reused by another repository."
  type        = number
  default     = 1491829543
}

variable "github_environment" {
  description = "The protected GitHub environment whose jobs may use the deploy role. It requires the owner's approval."
  type        = string
  default     = "aws"
}

variable "github_oidc_provider_exists" {
  description = "Set to true if the account already has GitHub's OIDC provider (token.actions.githubusercontent.com). An account can hold only one, and other projects may use it."
  type        = bool
  default     = false
}

variable "allowed_instance_types" {
  description = "The only instance types the deploy role may launch, so a mistake cannot start something expensive."
  type        = list(string)
  default     = ["t3a.xlarge", "t3.xlarge"]
}
