#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
temp_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"

umask 077
output_dir="$(mktemp -d "${temp_root%/}/tailscale-acl.XXXXXX")"
chmod 0700 -- "${output_dir}"
output="${output_dir}/policy.generated.json"
tmp_output="$(mktemp "${output}.XXXXXX")"
cleanup() {
  rm -f -- "${tmp_output}" "${output}"
  rmdir -- "${output_dir}" 2>/dev/null || true
}
trap cleanup EXIT

{
  sops --decrypt "${repo_root}/secrets.sops.json" || exit 1
  sops --decrypt "${repo_root}/secrets.proxmox.sops.json" || exit 1
  cat \
    "${repo_root}/policy/grants.json" \
    "${repo_root}/policy/ssh.json" \
    "${repo_root}/policy/tests.json" \
    "${repo_root}/policy/tag-owners.json"
} | jq -s '
      if length != 6 then
        error("expected two encrypted secrets fragments and four policy fragments")
      elif any(.[]; type != "object") then
        error("every policy fragment must be a JSON object")
      else
        . as $parts
        | $parts[0] as $base_secrets
        | $parts[1] as $host_fragment
        | if ($host_fragment | keys) != ["hosts"] then
            error("the Proxmox secrets fragment must contain only hosts")
          elif ($base_secrets.hosts | type) != "object" then
            error("the base secrets fragment must contain a hosts object")
          elif ($host_fragment.hosts | type) != "object" then
            error("the Proxmox secrets fragment must contain a hosts object")
          else
            ($host_fragment.hosts | keys) as $aliases
            | if ($aliases | length) == 0 then
                error("the Proxmox secrets fragment must contain host aliases")
              elif any($aliases[]; (test("^private-[a-z0-9-]+$") | not)) then
                error("Proxmox host aliases must use private-* names")
              elif any($aliases[]; . as $alias | ($base_secrets.hosts | has($alias))) then
                error("duplicate private host alias")
              elif any($aliases[]; . as $alias | ($host_fragment.hosts[$alias] | type != "string" or (endswith("/32") | not))) then
                error("Proxmox host aliases must contain individual /32 addresses")
              else
                ($base_secrets + {"hosts": ($base_secrets.hosts + $host_fragment.hosts)}) as $merged_secrets
                | [$merged_secrets, $parts[2], $parts[3], $parts[4], $parts[5]] as $fragments
                | [ $fragments[] | keys_unsorted[] ] as $keys
                | if ($keys | length) != ($keys | unique | length) then
                    error("duplicate top-level policy keys")
                  else
                    $fragments | add
                  end
              end
          end
      end
    ' > "${tmp_output}"
chmod 0600 -- "${tmp_output}"
mv -f -- "${tmp_output}" "${output}"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'policy_file=%s\n' "${output}" >> "${GITHUB_OUTPUT}"
fi
printf '%s\n' "${output}"
trap - EXIT
