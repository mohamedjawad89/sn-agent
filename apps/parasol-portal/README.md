# MSG Service Desk portal

The portal of the demo: a [Quarkus](https://quarkus.io) back end with the assistant built in, and a React and PatternFly
front end that [Quarkus Quinoa](https://docs.quarkiverse.io/quarkus-quinoa/dev/index.html) builds into it.

- **On a cluster:** the install builds `app/Containerfile`. See the README at the root of this repository.
- **On a laptop, front end only, with mock data:** "Run the portal on your laptop" in the same README.
- **Settings:** `app/src/main/resources/application.properties`.
- **Tests:** `./mvnw test` in `app/`, and `npm ci && npm test` in `app/src/main/webui/`. Needs Java 21 and Node.js 18 or newer.

It started as a copy of the Parasol Insurance sample application, under the license in `LICENSE`. The names `parasol-portal` and
`org.parasol` come from there. The claims screens, their data and their pictures are no longer in it.
