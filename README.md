# AWS SSO Bedrock to Vault

Small utility for refreshing AWS SSO credentials and storing Amazon Bedrock access in HashiCorp Vault for tools such as CodeTether.

## What it does

1. Uses an AWS CLI SSO profile you provide.
2. Runs `aws sso login` if the session is expired.
3. Exports temporary AWS credentials from that profile.
4. Verifies Bedrock access in the selected AWS region.
5. Stores the temporary credentials in Vault at `secret/codetether/providers/bedrock` by default.

## Who this is for

Use this if:

- you authenticate to AWS with IAM Identity Center / AWS SSO
- you want CodeTether to use Bedrock through temporary AWS credentials
- you do not want to store long-lived AWS access keys in config files

## Requirements

- `aws`
- `vault`
- `jq`
- `docker` only if you want the script to auto-start a local Vault container

## Configure AWS SSO first

This repository does not create your AWS SSO profile for you. You need to create one with the AWS CLI first.

Official AWS documentation:

- AWS CLI IAM Identity Center / SSO setup:
  `https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html`
- `aws sso login` reference:
  `https://docs.aws.amazon.com/cli/latest/reference/sso/login.html`
- `aws configure export-credentials` reference:
  `https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html`
- Bedrock model listing reference:
  `https://docs.aws.amazon.com/cli/latest/reference/bedrock/list-foundation-models.html`

Typical first-time setup:

```bash
aws configure sso
```

That command creates an AWS profile in `~/.aws/config`. After that, you can sign in with:

```bash
aws sso login --profile your-aws-profile
```

## How the script works with your AWS account

You provide your own AWS CLI profile name. The script then:

- checks whether your SSO session is valid
- runs `aws sso login --profile ...` if it is not
- exports temporary credentials for that profile
- confirms those credentials can call Bedrock
- writes the credentials into Vault in the format CodeTether expects

Nothing in this repository is tied to a specific AWS account, SSO start URL, role name, or organization.

## Usage

Basic usage:

```bash
./aws-sso-bedrock-to-vault.sh --profile your-aws-profile
```

Optional arguments:

```bash
./aws-sso-bedrock-to-vault.sh \
  --profile your-aws-profile \
  --provider-id bedrock \
  --region us-east-1
```

Optional environment overrides:

```bash
AWS_PROFILE=your-aws-profile
VAULT_ADDR=http://127.0.0.1:8200
VAULT_TOKEN=root
VAULT_MOUNT=secret
VAULT_SECRETS_PATH=codetether/providers
COMPOSE_FILE=/path/to/docker-compose.yml
```

## Vault output shape

By default the script writes this secret path:

```bash
secret/codetether/providers/bedrock
```

And it stores these fields:

```text
aws_access_key_id
aws_secret_access_key
aws_session_token
region
```

That matches the Bedrock credential shape CodeTether can consume from Vault.

## Security

This repository intentionally contains no AWS account IDs, SSO start URLs, profile names, tokens, or credentials.
