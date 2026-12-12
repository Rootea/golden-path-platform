FROM eclipse-temurin:21.0.13.1_2-jdk-noble@sha256:43151467884a80872f6b3683c08969a8d07188ce3d0c357da52bb7e931c350c1 AS build
WORKDIR /src
COPY .mvn/ .mvn/
COPY mvnw pom.xml ./
# No cache mount on /root/.m2: the GHA cache backend does not export mounts, the deps must stay in this layer.
RUN sh mvnw -B -ntp dependency:go-offline
COPY src/main/ src/main/
RUN sh mvnw -B -ntp -DskipTests package \
 && java -Djarmode=tools -jar target/orders-api-*.jar extract --layers --application-filename application.jar --destination /extracted

FROM gcr.io/distroless/java21-debian13:nonroot@sha256:249e69f52732caa6fe4d316fbad209a624ca9652f9c3f61a0dfc91105bdee0e3
WORKDIR /app
ENV CACHE_DIR=/tmp/orders-cache \
    JAVA_TOOL_OPTIONS="-XX:MaxRAMPercentage=75.0 -XX:+ExitOnOutOfMemoryError"
COPY --from=build /extracted/dependencies/ ./
COPY --from=build /extracted/snapshot-dependencies/ ./
COPY --from=build /extracted/application/ ./
USER 65532:0
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "application.jar"]
