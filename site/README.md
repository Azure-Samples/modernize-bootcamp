# Bootcamp website

The website uses Jekyll and Just the Docs. Docker runs Ruby and its dependencies so local development does not require installing Ruby on Windows.

## Preview locally

Start Docker Desktop with its **Linux engine**. From the repository root, run:

```powershell
.\site\Preview.ps1
```

Open **http://localhost:4000**. Keep the command running while reviewing. To use a different port:

```powershell
.\site\Preview.ps1 -Port 4001
```

The preview binds only to the local computer. The repository is mounted read-only; only the ignored generated-content and HTML-output directories are writable. Gems are cached in a project-specific Docker volume.

Edit the original Markdown or website templates, wait for the container to report a rebuild, and refresh the browser. Source Markdown, referenced images, the content map, and template/style edits are polled automatically. Restart after changing Jekyll configuration or the preview/build scripts:

```powershell
docker compose -f .\site\compose.yml restart site
```

After dependency changes, rebuild the image and update its gem cache:

```powershell
docker compose -f .\site\compose.yml build
docker compose -f .\site\compose.yml run --rm --no-deps site bundle install --frozen
```

Update `Gemfile.lock` deliberately when changing `Gemfile`, before using the frozen build. A Ruby/Bundler installation or a temporary Ruby container can generate the lockfile; do not hand-edit dependency resolutions.

## Content and presentation

- [content.yml](content.yml) maps the original README/lab/reference files to stable website routes and navigation metadata.
- [templates/](templates/) contains the landing page, challenge catalog, layouts, and dark theme overrides.
- [scripts/prepare.rb](scripts/prepare.rb) renders original Markdown into ignored `.generated/` pages, adds callouts/heading aliases, rewrites source-relative links, and copies only referenced images.
- Fenced plain-text prompts (with `text` or no language) use the same code-block styling and copy button as terminal commands. Their text is preserved; paste prompts into Copilot Chat, not the terminal.
- [scripts/preview.rb](scripts/preview.rb) watches the selected inputs and serves the real Jekyll site.
- Challenge instruction files remain unchanged. The website displays eight numbered challenges without day groupings, but retains the instructions' lab names, prerequisites, internal exercises, and Skillable-specific setup steps.
- Getting Started links first to the self-paced Deployment Quickstart. An optional Deployment Reference groups the architecture, detailed troubleshooting, and source-environment connection guides; scripts and infrastructure source remain GitHub links, not website downloads.
- Copilot Essentials and Talking Points are included. Other repository resources link to GitHub rather than being published wholesale.
- The project site is configured for `https://azure-samples.github.io/modernize-bootcamp/`. The local preview uses an empty base URL.

Generated pages are not an editing surface. Edit their original Markdown instead. The preparation step preserves literal code, including Liquid-like examples, and renders Markdown inside the labs' HTML tables and collapsible details.

## Validate

Stop the preview first so a validation build cannot replace the running preview's generated content:

```powershell
docker compose -f .\site\compose.yml stop site
docker compose -f .\site\compose.yml run --rm --no-deps --workdir /workspace/site/tests site bundle exec ruby content_test.rb
docker compose -f .\site\compose.yml run --rm --no-deps --workdir /workspace/site/scripts site bundle exec ruby build.rb
docker compose -f .\site\compose.yml run --rm --no-deps --workdir /workspace/site/scripts site bundle exec ruby build.rb /modernize-bootcamp
```

The `/workspace/...` working directories above are **inside the Linux container**; the Compose file path is a Windows host path.

Checks cover adapter behavior, all planned output pages, local links and fragments, images, search coverage, and published-content allowlisting. An unresolved local reference fails preparation explicitly. Existing environment-specific external links are preserved, not checked against live Azure or Skillable environments.

Restart the preview with `.\site\Preview.ps1`. Use the integrated browser to review search, mobile navigation, copy controls, tables, screenshots, and collapsible code examples.

## Publish later, only after review

The [Pages workflow](../.github/workflows/pages.yml) is **manual-only** (`workflow_dispatch`). There is no push-triggered deployment.

When the local site is approved:

1. Review the selected content for public publication, including lab environment assumptions.
2. Commit and push the reviewed site files and workflow.
3. In the repository's **Settings > Pages**, select **GitHub Actions** as the source, subject to organization policy.
4. In **Actions > Bootcamp GitHub Pages**, deliberately run the workflow.
5. Review the build and deployment logs, then verify the published project URL.

The workflow uses the same locked Ruby dependencies, content preparation, adapter tests, and project-prefix validation as the local build. Deployment uses the `github-pages` environment and can be protected with an approval rule. No custom domain is configured.
Actions are pinned to full commit SHAs to satisfy repository policy. Update the SHA pins deliberately when updating actions. The workflow packages the Pages tarball directly and uses a pinned upload action because the Pages upload composite action contains a tag-pinned dependency.

## Troubleshooting and cleanup

- **Docker engine unavailable:** start Docker Desktop and select its Linux engine.
- **Port already in use:** choose another port with `-Port`; do not stop other applications.
- **Missing source image or link:** fix the source reference or explicitly adjust the content map. The build does not silently substitute missing content.
- **Configuration changes do not appear:** restart the site container.
- **Build failure:** inspect the Jekyll/Ruby error in the terminal or `docker compose -f .\site\compose.yml logs --tail 80 site`.
- **Sass deprecation warnings:** the upstream theme currently uses deprecated Sass imports/functions. These warnings do not indicate a failed build; actual build/validation errors still stop the command.

Stop and remove only this project's containers/network:

```powershell
docker compose -f .\site\compose.yml down
```

To also remove this project's gem-cache volume:

```powershell
docker compose -f .\site\compose.yml down --volumes
```

The generated `site\.generated` and `site\_site` folders are ignored by Git and may be removed after stopping the preview. Do not use global Docker prune commands; they can affect other projects.
