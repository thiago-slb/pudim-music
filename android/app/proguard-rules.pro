# WorkManager (background downloads, Downloads.kt) creates these by reflection. Without the rules
# R8 drops the no-argument constructor of the generated Room database and the release app crashes
# at launch, before Flutter starts (NoSuchMethodException: WorkDatabase_Impl.<init>).
-keep class * extends androidx.room.RoomDatabase { <init>(...); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class * extends androidx.work.ListenableWorker {
    <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class * extends androidx.work.InputMerger { <init>(); }
