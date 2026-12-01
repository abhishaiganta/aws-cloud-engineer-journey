# Week 10: CI/CD with GitHub Actions and OIDC

## What the pipeline does

My workflow (`.github/workflows/deploy.yml`, copied here as the deliverable) runs every time I push a change to `propertylite/` on `main`. It checks out the code, gets temporary AWS credentials, builds the PropertyLite Docker image, pushes it to ECR, and tells ECS to replace the running task with one that uses the new image. The last step waits until the new task is actually running, so a green check means the new version is live, not just that a deploy was requested. To prove it ships real code changes, I changed the `/health` route to also return `"version": "1.1"`, pushed it, and after the run finished, `curl` against the new task returned the version marker.

## Why OIDC is safer than storing AWS access keys in GitHub

The old way to let GitHub Actions deploy to AWS is to create an IAM user, generate an access key, and paste the key ID and secret into GitHub as repository secrets. That key never expires on its own, so if it ever leaks (a log that prints it, a compromised GitHub account, a malicious third-party action, or a fork), someone has working access to my AWS account until I notice and rotate it. It also has to be rotated by hand, and the same key works from anywhere in the world, not just from my pipeline.

With OIDC there is no AWS secret stored in GitHub at all. I registered GitHub's identity provider (`token.actions.githubusercontent.com`) in IAM once. When a workflow run starts, GitHub issues it a short-lived signed token that says exactly which repo and branch it's running for. The `configure-aws-credentials` step trades that token with AWS STS for temporary credentials that expire after about an hour. AWS only agrees if the token matches the trust policy on my `github-actions-deploy-role`, which is scoped to my exact repository with audience `sts.amazonaws.com`. GitHub now sends the subject with immutable account and repo IDs (`repo:abhishaiganta@235392252/aws-cloud-engineer-journey@1416723464:ref:refs/heads/main`), so my first runs failed with `Not authorized to perform sts:AssumeRoleWithWebIdentity` until I found the real value in CloudTrail and added it to the condition. The IDs are actually safer, because a renamed or recreated repo with the same name gets a different ID, so another repo, even one I own, can't assume the role.

So compared to access keys: there is nothing long-lived to steal, credentials expire on their own, nothing needs rotating, and access is tied to my specific repository instead of whoever holds a string. The one thing to keep tight is the trust policy. Using `repo:*` instead of my exact repo would let any GitHub repository assume the role, which defeats the point.

## Permissions

For this lab the role has `AmazonECS_FullAccess` and `AmazonEC2ContainerRegistryPowerUser`. That's broader than the pipeline needs, and in a real setup I'd replace it with a custom policy that only allows pushing to the `property-api` repository and updating the one ECS service.
