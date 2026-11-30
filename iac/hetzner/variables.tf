variable "hcloud_token" {
  description = "Hetzner Cloud API token."
  type        = string
  sensitive   = true
}

# Storage Box password policy (docs.hetzner.cloud, Storage Boxes > Password
# policy): 12-128 characters from a fixed set, at least one upper, one lower,
# one digit and one special character. The breach check runs at the API only.
variable "storagebox_password" {
  description = "Storage Box main account password (GitHub secret HETZNER_STORAGEBOX_PASSWORD)."
  type        = string
  sensitive   = true

  validation {
    condition = (
      can(regex("^[a-zA-ZÄÖÜäöüß0-9^°!§$%/()=?+#\\-.,;:~*@{}_&]{12,128}$", var.storagebox_password)) &&
      can(regex("[A-ZÄÖÜ]", var.storagebox_password)) &&
      can(regex("[a-zäöüß]", var.storagebox_password)) &&
      can(regex("[0-9]", var.storagebox_password)) &&
      can(regex("[\\^°!§$%/()=?+#\\-.,;:~*@{}_&]", var.storagebox_password))
    )
    error_message = "Storage Box password policy: 12-128 allowed characters, with upper, lower, digit and special."
  }
}

variable "storagebox_subaccount_password" {
  description = "Storage Box subaccount password (GitHub secret HETZNER_STORAGEBOX_SUBACCOUNT_PASSWORD)."
  type        = string
  sensitive   = true

  validation {
    condition = (
      can(regex("^[a-zA-ZÄÖÜäöüß0-9^°!§$%/()=?+#\\-.,;:~*@{}_&]{12,128}$", var.storagebox_subaccount_password)) &&
      can(regex("[A-ZÄÖÜ]", var.storagebox_subaccount_password)) &&
      can(regex("[a-zäöüß]", var.storagebox_subaccount_password)) &&
      can(regex("[0-9]", var.storagebox_subaccount_password)) &&
      can(regex("[\\^°!§$%/()=?+#\\-.,;:~*@{}_&]", var.storagebox_subaccount_password))
    )
    error_message = "Storage Box password policy: 12-128 allowed characters, with upper, lower, digit and special."
  }
}
