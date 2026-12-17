// Jenkins (parafara) multibranch pipeline. Every branch and pull request runs the tests and builds the image on
// the Docker agent; main also ships the image to the Docker host (Proxmox CT 101) over SSH and replaces the
// Compose project tlitodos (deploy/compose.yaml) only after a candidate passes its health check (deploy/deploy.sh).
// Credentials: agent-ssh (SSH key for root on CT 101) and tlitodos-env (secret file, the container's .env).
pipeline {
  agent { label 'docker' }

  options {
    disableConcurrentBuilds()
    timeout(time: 30, unit: 'MINUTES')
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  environment {
    DEPLOY_HOST = 'tlitodos.internal.parafara.cloud'
  }

  stages {
    stage('Test') {
      steps {
        script {
          // BUILD_TAG holds the URL-encoded branch name (feat%2Fx); Docker tags allow only [A-Za-z0-9_.-].
          env.TEST_IMAGE = "tlitodos-backend-test:${env.BUILD_TAG.replaceAll(/[^A-Za-z0-9_.-]/, '-').take(128)}"
        }
        sh 'docker build --target test --tag "$TEST_IMAGE" .'
      }
      post {
        always {
          sh 'docker image rm "$TEST_IMAGE" || true'
        }
      }
    }

    stage('Build') {
      steps {
        script {
          env.TAG = env.GIT_COMMIT.take(12)
          env.IMAGE = "tlitodos-backend:${env.TAG}"
        }
        sh 'docker build --tag "$IMAGE" .'
      }
    }

    stage('Deploy') {
      when { branch 'main' }
      steps {
        withCredentials([
          sshUserPrivateKey(credentialsId: 'agent-ssh', keyFileVariable: 'SSH_KEY', passphraseVariable: 'SSH_PASSPHRASE'),
          file(credentialsId: 'tlitodos-env', variable: 'APP_ENV'),
        ]) {
          sh '''#!/bin/bash
            set -euo pipefail
            # Load the (passphrase-protected) key into a private ssh-agent; host keys come from /etc/ssh/ssh_known_hosts.
            eval "$(ssh-agent -s)" > /dev/null
            askpass=$(mktemp)
            trap 'rm -f "$askpass"; ssh-agent -k > /dev/null' EXIT
            printf '#!/bin/sh\\nprintf "%%s\\\\n" "$SSH_PASSPHRASE"\\n' > "$askpass"
            chmod 0700 "$askpass"
            SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none ssh-add "$SSH_KEY" < /dev/null
            remote() { ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "root@$DEPLOY_HOST" "$@"; }

            remote 'umask 077 && cat > /opt/tlitodos/app.env.new && mv /opt/tlitodos/app.env.new /opt/tlitodos/app.env' < "$APP_ENV"
            remote 'cat > /opt/tlitodos/compose-blue-green.yaml.new && mv /opt/tlitodos/compose-blue-green.yaml.new /opt/tlitodos/compose-blue-green.yaml' < deploy/compose.yaml
            docker save "$IMAGE" | gzip -1 | remote 'gunzip | docker load'
            remote sh -s -- "$TAG" < deploy/deploy.sh
          '''
        }
      }
    }
  }

  post {
    always {
      // Keep the agent's disk bounded: drop this build's image once it has been shipped or failed.
      sh '[ -z "${IMAGE:-}" ] || docker image rm "$IMAGE" || true'
      sh 'docker builder prune --force --filter until=168h || true'
    }
  }
}
