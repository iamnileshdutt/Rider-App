allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory = rootProject.layout.buildDirectory
    .dir("../../build")
    .get()

rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    // Redirect only the :app module build output to project-level build/.
    // Plugin subprojects keep their default build dir to avoid
    // Windows cross-drive "different roots" errors when pub cache
    // is on a different drive than the project.
    if (project.name == "app") {
        project.layout.buildDirectory.value(newBuildDir.dir("app"))
    }
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
