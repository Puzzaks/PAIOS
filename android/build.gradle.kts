allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)

    // firebase_remote_config 6.4.0 & m3x_mesh 1.2.0 skip kotlin-android assuming builtInKotlin=true,
    // which leaves their Kotlin sources uncompiled while android.builtInKotlin=false is active for other plugins.
    if ((name == "firebase_remote_config" || name == "m3x_mesh") && findProperty("android.builtInKotlin")?.toString() == "false") {
        pluginManager.withPlugin("com.android.library") {
            if (!plugins.hasPlugin("org.jetbrains.kotlin.android")) {
                pluginManager.apply("org.jetbrains.kotlin.android")
                tasks.withType(org.jetbrains.kotlin.gradle.tasks.KotlinCompile::class.java).configureEach {
                    compilerOptions {
                        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
                    }
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
