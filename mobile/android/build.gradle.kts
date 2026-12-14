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
}
subprojects {
    plugins.withId("com.android.library") {
        val androidExtension = extensions.findByName("android")
        if (androidExtension != null) {
            try {
                val getNamespace = androidExtension.javaClass.getMethod("getNamespace")
                if (getNamespace.invoke(androidExtension) == null) {
                    val manifestFile = file("src/main/AndroidManifest.xml")
                    val pkg = if (manifestFile.exists()) {
                        Regex("""package\s*=\s*"([^"]+)"""")
                            .find(manifestFile.readText())
                            ?.groupValues
                            ?.getOrNull(1)
                    } else {
                        null
                    }
                    if (pkg != null) {
                        val setNamespace =
                            androidExtension.javaClass.getMethod("setNamespace", String::class.java)
                        setNamespace.invoke(androidExtension, pkg)
                    }
                }
            } catch (_: Exception) {}
        }
    }
    afterEvaluate {
        val androidExtension = extensions.findByName("android")
        if (androidExtension != null && name == "tdlib") {
            try {
                val compileSdkMethod =
                    androidExtension.javaClass.getMethod("compileSdkVersion", Int::class.javaPrimitiveType)
                compileSdkMethod.invoke(androidExtension, 37)
            } catch (_: Exception) {}
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
