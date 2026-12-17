// Jenkins Shared Library twin of .github/workflows/platform-ci.yml: same ci/*.sh and gates, only the glue differs. Not run in this case.
// Needs: Pipeline: Declarative, Credentials Binding, Lockable Resources; agents labelled `docker` with bash, git, docker buildx, jq.
def call(Map cfg) {
  String app = cfg.app
  String type = cfg.type // java | nextjs
  String path = cfg.path ?: "apps/${app}"
  String image = "${cfg.registry ?: 'ghcr.io/rootea/golden-path-platform'}/${app}"

  pipeline {
    agent { label 'docker' }
    options {
      timeout(time: 45, unit: 'MINUTES')
      disableConcurrentBuilds()
      buildDiscarder(logRotator(numToKeepStr: '30'))
    }
    environment {
      APP = "${app}"
      APP_TYPE = "${type}"
      APP_PATH = "${path}"
      IMAGE = "${image}"
      TOOLS = "${env.WORKSPACE}/.tools"
    }
    stages {
      stage('Checks') {
        parallel {
          stage('Build and unit test') {
            steps {
              dir(path) {
                script {
                  sh(type == 'java' ? 'sh mvnw -B -ntp verify' : 'npm ci --ignore-scripts && npm test')
                }
              }
            }
          }
          stage('hadolint') {
            steps { sh 'bash ci/install-tools.sh "$TOOLS" hadolint && "$TOOLS/hadolint" "$APP_PATH/Dockerfile"' }
          }
          stage('Semgrep') {
            steps { sh 'bash ci/semgrep.sh "$APP_PATH" "$APP_TYPE" reports/semgrep' }
          }
          stage('Render and kubeconform') {
            steps { sh 'bash ci/install-tools.sh "$TOOLS" helm kubeconform && PATH="$TOOLS:$PATH" bash ci/render-and-validate.sh "$APP"' }
          }
        }
      }
      stage('Image: build, Trivy, runtime policy smoke test') {
        steps {
          script {
            env.TAG = "sha-${env.GIT_COMMIT.take(12)}"
            env.REF = "${image}:${env.TAG}"
          }
          sh 'docker buildx build --load --provenance=false --cache-from "type=registry,ref=$IMAGE:buildcache" -t "$REF" "$APP_PATH"'
          sh 'bash ci/install-tools.sh "$TOOLS" trivy && PATH="$TOOLS:$PATH" bash ci/trivy-gate.sh "$REF" reports/trivy'
          sh 'bash ci/smoke-test.sh "$REF" "$APP_TYPE"'
        }
      }
      // Registry login only after the image has run: no credential is on the agent while built code executes.
      stage('Push') {
        when { branch 'main' }
        steps {
          withCredentials([usernamePassword(credentialsId: 'ghcr-push', usernameVariable: 'REG_USER', passwordVariable: 'REG_TOKEN')]) {
            sh '''
              echo "$REG_TOKEN" | docker login ghcr.io -u "$REG_USER" --password-stdin
              docker push "$REF"
              docker buildx build --cache-to "type=registry,ref=$IMAGE:buildcache,mode=max" "$APP_PATH"
              docker logout ghcr.io
            '''
          }
          script { env.DIGEST = sh(script: 'bash ci/resolve-digest.sh "$REF"', returnStdout: true).trim() }
        }
      }
      stage('Update dev (Git commit, no cluster access)') {
        when { branch 'main' }
        environment {
          GIT_AUTHOR_NAME = 'platform-bot'
          GIT_AUTHOR_EMAIL = 'platform-bot@users.noreply.github.com'
          GIT_COMMITTER_NAME = 'platform-bot'
          GIT_COMMITTER_EMAIL = 'platform-bot@users.noreply.github.com'
        }
        steps {
          lock('gitops-dev-pointer') {
            withCredentials([gitUsernamePassword(credentialsId: 'gitops-bot')]) {
              sh 'bash ci/deploy-dev.sh "$APP" "$IMAGE" "$TAG" "$DIGEST"'
            }
          }
        }
      }
    }
    post {
      always { archiveArtifacts artifacts: 'reports/**', allowEmptyArchive: true }
    }
  }
}
