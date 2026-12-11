#!/bin/bash

# Mount docker storage volume
sudo mkfs -t xfs ${docker_storage_volume_device_name}
sudo mkdir -p /var/lib/docker
sudo mount -o prjquota ${docker_storage_volume_device_name} /var/lib/docker

# Configure ECS with Docker
echo ECS_CLUSTER="${ecs_cluster_name}" >> /etc/ecs/ecs.config
echo ECS_ENGINE_AUTH_TYPE=dockercfg >> /etc/ecs/ecs.config
echo 'ECS_ENGINE_AUTH_DATA={"https://index.docker.io/v1/": { "auth": "${dockerhub_token}", "email": "${dockerhub_email}"}}' >> /etc/ecs/ecs.config
# Set low task cleanup - reduces chance of docker thin pool running out of free space
echo "ECS_ENGINE_TASK_CLEANUP_WAIT_DURATION=15m" >> /etc/ecs/ecs.config
# Set ECS logging drivers
# Optional: ["json-file","syslog","awslogs","fluentd","gelf","journald","splunk","awsfirelens"]
echo 'ECS_AVAILABLE_LOGGING_DRIVERS=["json-file","syslog","awslogs"]' >> /etc/ecs/ecs.config
%{~ if log_debug_mode }
echo "ECS_LOGLEVEL=debug" >> /etc/ecs/ecs.config
%{~ endif }

# Configure Docker options
sed -i s/OPTIONS/#OPTIONS/ /etc/sysconfig/docker
echo 'OPTIONS="--default-ulimit nofile=1024:4096 --storage-opt overlay2.size=${docker_storage_size}G"' >> /etc/sysconfig/docker
%{~ if log_debug_mode }
echo '{"debug": true}' >> /etc/docker/daemon.json
%{~ endif }
sudo service docker restart

# Install useful packages
sudo dnf -y update --security

if ! command -v aws &> /dev/null
then
  sudo dnf -y install aws-cli
fi

sudo dnf -y install \
  jq \
  rsync

# Add kernel live patching
sudo dnf -y install kpatch-dnf
sudo dnf -y install kernel-livepatch auto

sudo dnf -y install kpatch-runtime
sudo systemctl enable --now --no-block kpatch.service

%{~ if syslog_endpoint != "" }
# Configure Syslog
sudo dnf -y install \
  rsyslog-openssl

{
  echo "\$DefaultNetstreamDriverCAFile /etc/ssl/certs/ca-bundle.crt"
  echo "\$ActionSendStreamDriver ossl # use ossl netstream driver"
  echo "\$ActionSendStreamDriverMode 1 # require TLS"
  echo "\$ActionSendStreamDriverAuthMode x509/name # authenticate by hostname"
%{~ if syslog_permitted_peer != ""}
  echo "\$ActionSendStreamDriverPermittedPeer ${syslog_permitted_peer}"
%{~ endif }
  echo "*.*     @@${rsyslog_endpoint}:${syslog_port}"
} > /etc/rsyslog.d/syslog-remote.conf

sudo systemctl enable --now --no-block rsyslog
%{ endif }

%{~ if efs_id != ""}
# EFS
sudo mkdir -p /mnt/efs
sudo dnf -y install nfs-utils
echo '${efs_id}.efs.${region}.amazonaws.com:/ /mnt/efs nfs4 nfsvers=4.1,rsize=1048576,wsize=1048576,hard,timeo=600,retrans=2 0 0' | sudo tee -a /etc/fstab
sudo mount -a
%{if efs_dirs != "" ~}
cd /mnt/efs
mkdir -p ${efs_dirs}
cd ..
%{~ endif}%{endif}

# Nightly security updates within the AMI's release. The container runtime and
# kernel are left to AMI replacement and live patching: updating docker,
# containerd, runc or ecs-init restarts Docker and every task on the node, and a
# new kernel needs a reboot.
sudo dnf -y install dnf-automatic
cat << 'EOF' | sudo tee /etc/dnf/automatic.conf > /dev/null
[commands]
upgrade_type = security
random_sleep = 0
network_online_timeout = 60
download_updates = yes
apply_updates = yes

[emitters]
emit_via = stdio

[base]
debuglevel = 1
excludepkgs = docker containerd runc ecs-init kernel kernel-modules-extra kernel6.12*
EOF
sudo mkdir -p /etc/systemd/system/dnf-automatic-install.timer.d
cat << 'EOF' | sudo tee /etc/systemd/system/dnf-automatic-install.timer.d/overnight.conf > /dev/null
[Timer]
OnCalendar=
OnCalendar=*-*-* 01:00:00
RandomizedDelaySec=3h
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now --no-block dnf-automatic-install.timer

# Ensure the ecs service has started
sudo systemctl start --no-block ecs
