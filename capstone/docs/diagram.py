"""Architecture diagram as code.  pip install matplotlib && python diagram.py
Writes architecture.png next to this file."""
import os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch

W, H = 16, 11
fig, ax = plt.subplots(figsize=(W, H), dpi=130)
ax.set_xlim(0, W); ax.set_ylim(0, H); ax.axis("off")

C = dict(
    vpc="#f3f7fb", az="#ffffff", pub="#e8f4ea", priv="#eaf0fb", db="#fbeef0",
    alb="#8c4fff", ecs="#ed7100", rds="#2e73b8", sec="#dd344c", ops="#e7157b",
    ci="#24292f", grey="#5f6b7a",
)

def box(x, y, w, h, fc, ec="#5f6b7a", lw=1.2, ls="-", r=0.08, z=1):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle=f"round,pad=0,rounding_size={r}",
                                fc=fc, ec=ec, lw=lw, ls=ls, zorder=z))

def node(x, y, w, h, title, sub="", color="#333", z=5):
    box(x, y, w, h, "white", ec=color, lw=2, z=z)
    ax.add_patch(FancyBboxPatch((x, y + h - 0.09), w, 0.09, boxstyle="square,pad=0", fc=color, ec=color, zorder=z + 1))
    ax.text(x + w / 2, y + h / 2 + (0.13 if sub else 0), title, ha="center", va="center",
            fontsize=10.5, weight="bold", color="#16191f", zorder=z + 2)
    if sub:
        ax.text(x + w / 2, y + h / 2 - 0.2, sub, ha="center", va="center", fontsize=8, color="#414d5c", zorder=z + 2)

def arrow(p, q, color="#414d5c", text="", ls="-", rad=0.0, lw=1.6, tx=0, ty=0):
    ax.add_patch(FancyArrowPatch(p, q, arrowstyle="-|>", mutation_scale=14, color=color, lw=lw,
                                 ls=ls, connectionstyle=f"arc3,rad={rad}", zorder=8))
    if text:
        ax.text((p[0] + q[0]) / 2 + tx, (p[1] + q[1]) / 2 + ty, text, fontsize=8, color=color,
                ha="center", va="center", zorder=9,
                bbox=dict(fc="white", ec="none", pad=1.0, alpha=0.9))

def label(x, y, t, size=9, color="#414d5c", weight="normal", ha="left"):
    ax.text(x, y, t, fontsize=size, color=color, weight=weight, ha=ha, va="center", zorder=4)

ax.text(W / 2, H - 0.3, "PropertyLite on AWS: capstone production architecture (us-east-1)",
        ha="center", fontsize=15, weight="bold", color="#16191f")

# users + CI
node(6.6, 9.25, 2.8, 0.75, "Users / curl", "HTTP :80", C["grey"])
node(0.3, 9.45, 3.4, 0.95, "GitHub Actions", "test > build > blue/green > smoke", C["ci"])
node(12.4, 9.45, 3.3, 0.95, "ECR property-api", "scan on push, keep last 10", C["ecs"])
arrow((3.7, 10.2), (12.4, 10.2), C["ci"], "OIDC role (no keys): push :sha, promote :latest", ty=0.17)

# VPC
box(0.3, 0.35, 12.0, 8.8, C["vpc"], ec="#248814", lw=1.6, ls="--")
label(0.45, 8.95, "VPC propertylite-vpc  10.20.0.0/16  (Terraform module 5.8.1)", 9.5, "#248814", "bold")

for i, (az, x0) in enumerate((("us-east-1a", 0.55), ("us-east-1b", 6.4))):
    box(x0, 0.55, 5.65, 8.15, C["az"], ec="#7d8998", ls=":", lw=1.2)
    label(x0 + 0.12, 8.5, az, 9.5, "#414d5c", "bold")
    box(x0 + 0.15, 6.55, 5.35, 1.75, C["pub"], ec="#7aa116")
    label(x0 + 0.25, 8.12, f"public subnet 10.20.{i+1}.0/24", 8, "#3d6b09")
    box(x0 + 0.15, 3.35, 5.35, 3.0, C["priv"], ec="#147eba")
    label(x0 + 0.25, 6.17, f"private app subnet 10.20.{11+i}.0/24", 8, "#0b5c8a")
    box(x0 + 0.15, 0.75, 5.35, 2.4, C["db"], ec="#c7131f")
    label(x0 + 0.25, 2.98, f"isolated DB subnet 10.20.{21+i}.0/24 (no internet route)", 8, "#a1101a")

# ALB spanning both public subnets
node(2.2, 6.85, 8.2, 0.95, "Application Load Balancer  propertylite-alb",
     ":80 prod -> live TG     :8080 test -> idle TG     health check /health", C["alb"])
arrow((8.0, 9.25), (6.3, 7.8), C["grey"])
node(0.85, 6.85, 1.2, 0.95, "NAT GW", "single, AZ a", "#7aa116")

# ECS tasks
for x0, az in ((0.7, "a"), (6.55, "b")):
    node(x0 + 0.1, 4.75, 2.45, 1.05, "blue task", "Fargate 0.25 vCPU", "#147eba")
    node(x0 + 2.75, 4.75, 2.45, 1.05, "green task", "Fargate 0.25 vCPU", "#248814")
    label(x0 + 2.85, 4.52, "task-sg: 8080 from alb-sg only", 7.5, "#0b5c8a")
arrow((4.5, 6.85), (2.0, 5.8), C["alb"], rad=0.1)
arrow((8.0, 6.85), (10.6, 5.8), C["alb"], rad=-0.1)
label(6.75, 3.95, "ECS cluster training-cluster (Container Insights on)", 8.5, C["ecs"], "bold")
label(6.75, 3.62, "services property-api-blue / -green: 2 live + 1 warm standby", 8, C["ecs"])

# bastion
node(3.55, 3.5, 2.0, 0.8, "SSM bastion", "toggle, no SSH", C["grey"])

# RDS
node(0.85, 1.85, 3.0, 0.95, "RDS MySQL 8.4", "db.t4g.micro, encrypted, PITR", C["rds"])
label(0.95, 1.55, "training_data.rets_property  55,212 rows", 7.8, C["rds"])
box(6.7, 1.85, 3.0, 0.95, "white", ec=C["rds"], ls="--", lw=1.5, z=5)
ax.text(8.2, 2.33, "(Multi-AZ standby: off,\ndocumented upgrade path)", ha="center", va="center", fontsize=8, color=C["rds"], zorder=6)
arrow((2.0, 4.75), (2.2, 2.8), C["rds"], "3306 TLS", tx=0.35)
arrow((7.8, 4.75), (3.85, 2.5), C["rds"], "", rad=0.15)
arrow((4.2, 3.5), (3.6, 2.8), C["grey"], ls="--")

# Right column: managed services outside the VPC
node(12.6, 7.75, 3.1, 1.05, "Secrets Manager", "RDS-managed master secret", C["sec"])
node(12.6, 6.3, 3.1, 1.05, "CloudWatch", "logs, dashboard, 6 alarms", C["ops"])
node(12.6, 4.85, 3.1, 1.05, "SNS training-alerts", "email on ALARM / OK", C["ops"])
node(12.6, 3.4, 3.1, 1.05, "S3 tfstate bucket", "versioned, SSE, lockfile", "#7aa116")
node(12.6, 1.95, 3.1, 1.05, "IAM", "exec role, task role, OIDC role", C["sec"])
node(12.6, 0.5, 3.1, 1.05, "AWS Budgets", "$5/mo + zero-spend", C["grey"])

arrow((12.6, 8.25), (9.2, 5.75), C["sec"], "DB_PASSWORD injected\nat task start", rad=0.15, tx=0.6, ty=0.5)
arrow((11.95, 5.3), (12.6, 6.55), C["ops"], "logs +\nmetrics", rad=-0.2, tx=0.05, ty=0.0)
arrow((14.15, 6.3), (14.15, 5.9), C["ops"])
arrow((12.4, 9.7), (11.0, 5.8), C["ecs"], "image pull via NAT", rad=-0.25, tx=0.1, ty=0.3, ls="--")

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "architecture.png")
fig.savefig(out, bbox_inches="tight", facecolor="white")
print("wrote", out)
