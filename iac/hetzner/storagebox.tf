##############################################################################
# Off-site copy 3 (kaywoz/home0ps#255): Storage Box he-sto-storagebox-0101.
#
# The homenas writes through the subaccount only (SFTP, port 23, key
# installed by offsite-copy.sh --setup). Daily snapshots are managed here,
# through the API, so a compromised homenas can delete files but not the
# snapshots.
##############################################################################

resource "hcloud_storage_box" "offsite" {
  name             = "he-sto-storagebox-0101"
  storage_box_type = "bx21"
  location         = "hel1"
  password         = var.storagebox_password

  access_settings = {
    reachable_externally = true
    ssh_enabled          = true
    samba_enabled        = false
    webdav_enabled       = false
    zfs_enabled          = false
  }

  # Every day at 10:30 UTC: after the 06:00 local sync (max 4 h) has ended.
  snapshot_plan = {
    max_snapshots = 20
    hour          = 10
    minute        = 30
  }

  delete_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "hcloud_storage_box_subaccount" "offsite" {
  storage_box_id = hcloud_storage_box.offsite.id
  home_directory = "offsite/"
  password       = var.storagebox_subaccount_password
  description    = "off-site copy 3, rclone from the homenas"

  access_settings = {
    reachable_externally = true
    ssh_enabled          = true
    samba_enabled        = false
    webdav_enabled       = false
    readonly             = false
  }
}
