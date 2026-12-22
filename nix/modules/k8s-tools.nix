{ config, pkgs, ... }:

{
  # Kubernetes / hexhive cluster tools
  # hexhive クラスタ運用ツール — ノード OS 層(Talos)+ k8s CLI/TUI + Secrets(SOPS + age)
  # k8s 関連ツールはこのモジュールに集約する(dev-tools からは分離)
  # All Kubernetes-domain tooling lives here so ownership is unambiguous
  home.packages = with pkgs; [
    talosctl # Talos Linux CLI (hexhive node OS / ノード管理)
    kubectl # Kubernetes CLI
    k9s # Kubernetes TUI
    helm # Kubernetes package manager / パッケージ管理
    fluxcd # Flux CLI (GitOps bootstrap / GitOps の導入と操作)
    sops # Secrets encryption for git-committed files / コミット前の秘密暗号化
    age # Encryption backend for SOPS / SOPS の暗号化バックエンド
    # Pulumi: クラスタの外側にある SaaS のエッジ層 (DNS・トンネルなど) の IaC。言語は TypeScript なので、
    # Node.js 用の言語ホストを同梱する。リポジトリの mise.toml が版を決めている場所では、そちらが優先される。
    # Pulumi: IaC for the SaaS edge outside the cluster (DNS, tunnels, ...). Programs are TypeScript, so the
    # Node.js language host is bundled. A repo that pins Pulumi in its mise.toml keeps its own version.
    (pulumi.withPackages (ps: [ ps.pulumi-nodejs ]))
  ];
}
