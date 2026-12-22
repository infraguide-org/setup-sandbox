# conf

One folder per type of config. A lab can build on other labs, every lab brings its
files per type. The names set the order of merging, each lab picks its own, e.g. a
file of a lab can come before or after `10-setup-sandbox.yaml`:

```
conf/
├── env/          # the environment: networks, dns entries, servers
│   ├── 10-setup-sandbox.yaml
│   ├── 20-lab-ceph.yaml
│   └── 30-lab-incus.yaml
├── render/       # what is rendered from the sources, not merged
│   └── net-diagram.yaml  # the network diagram, the one of the lab replaces the others
├── tmuxp/        # tmux sessions
└── user-data.yaml  # cloud-init of the bare-metal host, the same for every lab
```

`scripts/get-config <folder>` merges the files of a folder in the order of their
names and prints the result, a later file wins:

```bash
scripts/get-config conf/env
```

* mappings: merged key by key, e.g. a lab changes only `ram` of a server
* lists of mappings with a name field (`name`, `id`, `window_name`, `path`): merged
  item by item, e.g. tmux windows by `window_name`
* other lists and plain values: the later one replaces the earlier
* `enabled: false` removes the mapping, e.g. a server the lab does not need:
  ```yaml
  server_conf:
    cephosd05:
      enabled: false
  ```
* `false` in place of a value that is not true/false removes the key, e.g. a dns
  entry: `recorder.services.lab.nfgd.net: false`

## Dependencies

`conf/meta.yaml` of a lab names the labs it builds on, like `dependencies:` in
`meta/main.yml` of an Ansible role. `create-env.sh` copies their files first, the lab
itself last:

```yaml
# lab-openstack/conf/meta.yaml
dependencies:
  - setup-sandbox
  - lab-ceph
```

## This repository

`env/10-setup-sandbox.yaml` is the base of every lab: the infra hosts router, dns,
registry, proxy and the networks. `env/15-deployment.yaml` adds the deployment host,
a lab changes it or drops it with `enabled: false`. create-env builds one group of
hosts per env file, so deployment comes after the proxy it fetches through. The other
hosts of a lab are in the files of the lab.

## On the sandbox

Filled by `create-env.sh` of the lab (`nfgd.net/setup/<LAB_NAME>`), with the files of
the lab and of the labs it builds on.

* `env.sh`: the lab of this sandbox, `export LAB_NAME=<lab>`, written by cloud-init
  (`user-data.yaml`) or by hand. The only place the name is set, read through
  `/etc/profile.d/60-lab.sh`.
* `token`, `download-enabled`, `download.key`, `download.crt`: written by
  `deploy/scripts/install.sh` for the download service
