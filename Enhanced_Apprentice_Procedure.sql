SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

ALTER PROCEDURE [dbo].[APR_Apprentice_NotEvaluated_Get_New] 
    @PresenceAbsenceParamID INT = NULL,
    @FullName NVARCHAR(200) = NULL,
    @PageNumber INT = 1,
    @PageSize INT = 10000
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TotalRowsCount INT,
            @RowsStart INT;

    -- مرتب‌سازی رکوردها بر اساس زمان برای هر کاربر و روز
    ;WITH OrderedRecords AS (
        SELECT 
            B.UserId,
            CAST(B.Date AS DATE) AS WorkDate,
            B.Date AS FullDateTime,
            ROW_NUMBER() OVER (PARTITION BY B.UserId, CAST(B.Date AS DATE) ORDER BY B.Date) AS RowNum
        FROM BAS_InOutDailyPersonnelsItem B
    ),
    -- جفت‌کردن ورود و خروج‌ها
    PairedRecords AS (
        SELECT 
            INREC.UserId,
            INREC.WorkDate,
            INREC.FullDateTime AS EnterTime,
            OUTREC.FullDateTime AS ExitTime,
            DATEDIFF(MINUTE, INREC.FullDateTime, OUTREC.FullDateTime) AS Duration
        FROM OrderedRecords INREC
        INNER JOIN OrderedRecords OUTREC
            ON INREC.UserId = OUTREC.UserId
            AND INREC.WorkDate = OUTREC.WorkDate
            AND INREC.RowNum = OUTREC.RowNum - 1
        WHERE INREC.RowNum % 2 = 1 -- فرد: ورود
          AND OUTREC.RowNum % 2 = 0 -- زوج: خروج
    ),
    -- بررسی تعداد رکوردها و اعتبار
    DailyCheck AS (
        SELECT 
            O.UserId,
            O.WorkDate,
            COUNT(*) AS TotalRecords,
            MAX(O.RowNum) AS MaxRow,
            CASE WHEN COUNT(*) % 2 = 0 THEN 1 ELSE 0 END AS IsValidCount
        FROM OrderedRecords O
        GROUP BY O.UserId, O.WorkDate
    ),
    -- محاسبه مجموع زمان حضور برای هر کاربر
    UserTotalMinutes AS (
        SELECT 
            P.UserId,
            SUM(P.Duration) AS TotalMinutes,
            COUNT(DISTINCT P.WorkDate) AS TotalWorkDays,
            AVG(CAST(P.Duration AS FLOAT)) AS AvgDailyMinutes,
            CASE 
                WHEN MIN(P.Duration) < 0 THEN 0
                ELSE 1
            END AS IsAllValid
        FROM PairedRecords P
        GROUP BY P.UserId
    ),
    -- آمار تفصیلی ساعت حضور
    UserAttendanceStats AS (
        SELECT 
            UTM.UserId,
            UTM.TotalMinutes,
            UTM.TotalWorkDays,
            UTM.AvgDailyMinutes,
            UTM.IsAllValid,
            -- محاسبه ساعت و دقیقه
            UTM.TotalMinutes / 60 AS TotalHours,
            UTM.TotalMinutes % 60 AS TotalMinutesRemainder,
            -- محاسبه میانگین روزانه
            CASE 
                WHEN UTM.TotalWorkDays > 0 THEN UTM.AvgDailyMinutes / 60
                ELSE 0
            END AS AvgDailyHours,
            CASE 
                WHEN UTM.TotalWorkDays > 0 THEN CAST(UTM.AvgDailyMinutes AS INT) % 60
                ELSE 0
            END AS AvgDailyMinutesRemainder
        FROM UserTotalMinutes UTM
    ),
    -- فرمت نهایی ساعت حضور
    UserAttendanceFormatted AS (
        SELECT 
            DC.UserId,
            DC.TotalRecords,
            UAS.TotalWorkDays,
            UAS.TotalHours,
            UAS.TotalMinutesRemainder,
            UAS.AvgDailyHours,
            UAS.AvgDailyMinutesRemainder,
            -- فرمت کلی ساعت حضور
            CASE 
                WHEN ISNULL(UAS.TotalMinutes,0) = 0 AND DC.TotalRecords = 0 THEN N'0:00' -- رکورد وجود نداشت
                WHEN DC.IsValidCount = 0 THEN N'نامعتبر'  -- تعداد فرد
                WHEN UAS.IsAllValid = 0 THEN N'نامعتبر'   -- خروج قبل از ورود
                ELSE CAST(UAS.TotalHours AS NVARCHAR(10)) + N':' + 
                     RIGHT('00' + CAST(UAS.TotalMinutesRemainder AS NVARCHAR(2)),2)
            END AS TotalAttendanceTime,
            -- فرمت میانگین روزانه
            CASE 
                WHEN ISNULL(UAS.TotalMinutes,0) = 0 AND DC.TotalRecords = 0 THEN N'0:00'
                WHEN DC.IsValidCount = 0 THEN N'نامعتبر'
                WHEN UAS.IsAllValid = 0 THEN N'نامعتبر'
                WHEN UAS.TotalWorkDays > 0 THEN 
                    CAST(UAS.AvgDailyHours AS NVARCHAR(10)) + N':' + 
                    RIGHT('00' + CAST(UAS.AvgDailyMinutesRemainder AS NVARCHAR(2)),2)
                ELSE N'0:00'
            END AS AvgDailyAttendanceTime,
            -- نمایش تعداد روزهای کاری
            ISNULL(UAS.TotalWorkDays, 0) AS WorkDaysCount
        FROM DailyCheck DC
        LEFT JOIN UserAttendanceStats UAS ON DC.UserId = UAS.UserId
    )

    -- ساخت جدول موقت با اطلاعات کارآموز و ساعت حضور تفصیلی
    SELECT 
        A.MyKey AS Apprentice_Key,
        A.FarsiFirstName + N' ' + A.FarsiLastName AS FullName,
        A.PresenceAbsenceParamID,
        ISNULL(
            CASE 
                WHEN X.ClassName = 'Renewal' THEN N'تجدید دوره'
                WHEN X.ClassName = 'Extension' THEN N'تمدید دوره'
                ELSE N'در انتظار ارزیابی'
            END, N'در انتظار ارزیابی'
        ) AS ClassName,
        -- ⭐ نمایش تفصیلی ساعات حضور ⭐
        ISNULL(UAF.TotalAttendanceTime, N'0:00') AS TotalAttendanceTime,
        ISNULL(UAF.AvgDailyAttendanceTime, N'0:00') AS AvgDailyAttendanceTime,
        ISNULL(UAF.WorkDaysCount, 0) AS TotalWorkDays,
        -- اطلاعات اضافی برای نمایش بهتر
        CASE 
            WHEN UAF.TotalHours IS NOT NULL THEN 
                N'مجموع: ' + UAF.TotalAttendanceTime + 
                N' | میانگین روزانه: ' + UAF.AvgDailyAttendanceTime + 
                N' | روزهای کاری: ' + CAST(UAF.WorkDaysCount AS NVARCHAR(10))
            ELSE N'اطلاعات حضور موجود نیست'
        END AS AttendanceSummary
    INTO #ApprenticeTMP
    FROM APR_Apprentice A
    OUTER APPLY (
        SELECT TOP 1 ER.ClassName
        FROM APR_EvaluationDetails E
        INNER JOIN APR_EvaluationResult ER
            ON ER.MyKey = E.APR_EvaluationFKey
        WHERE E.APR_ApprenticeFKey = A.MyKey
        ORDER BY ER.MyKey DESC
    ) X
    LEFT JOIN UserAttendanceFormatted UAF 
        ON UAF.UserId = CAST(A.PresenceAbsenceParamID AS NVARCHAR(100))
    WHERE A.APR_ApprenticeStatusFKey = 1
        AND (
            NOT EXISTS (
                SELECT 1 
                FROM APR_EvaluationDetails E
                WHERE E.APR_ApprenticeFKey = A.MyKey
            )
            OR X.ClassName IN ('Renewal','Extension')
        )
        AND (@PresenceAbsenceParamID IS NULL OR A.PresenceAbsenceParamID = @PresenceAbsenceParamID)
        AND (@FullName IS NULL OR (A.FarsiFirstName + N' ' + A.FarsiLastName) LIKE N'%' + @FullName + N'%');

    -- محاسبه تعداد کل
    SELECT @TotalRowsCount = COUNT(*) FROM #ApprenticeTMP;

    -- محاسبه شروع ردیف‌ها
    SET @RowsStart = (@PageNumber - 1) * @PageSize;

    IF @RowsStart >= @TotalRowsCount
    BEGIN
        SET @RowsStart = (@PageNumber - 2) * @PageSize;
        SET @PageNumber = @PageNumber - 1;
        IF @RowsStart < 0 SET @RowsStart = 0;
    END

    -- ⭐ خروجی اصلی با نمایش تفصیلی ساعات حضور ⭐
    SELECT 
        Apprentice_Key,
        FullName,
        PresenceAbsenceParamID,
        ClassName,
        TotalAttendanceTime AS [مجموع ساعات حضور],
        AvgDailyAttendanceTime AS [میانگین روزانه],
        TotalWorkDays AS [تعداد روزهای کاری],
        AttendanceSummary AS [خلاصه حضور]
    FROM #ApprenticeTMP
    ORDER BY TotalAttendanceTime DESC, Apprentice_Key DESC
    OFFSET @RowsStart ROWS FETCH NEXT @PageSize ROWS ONLY;

    -- اطلاعات صفحه‌بندی
    SELECT 
        @PageNumber AS PageNumber,
        CEILING(CAST(@TotalRowsCount AS FLOAT) / @PageSize) AS TotalPageCount,
        @TotalRowsCount AS TotalRowsCount;

    -- ⭐ گزارش خلاصه آماری ساعات حضور ⭐
    SELECT 
        COUNT(*) AS [تعداد کل کارآموزان],
        AVG(CASE WHEN TotalAttendanceTime != N'نامعتبر' AND TotalAttendanceTime != N'0:00' 
                 THEN TotalWorkDays ELSE NULL END) AS [میانگین روزهای کاری],
        MIN(CASE WHEN TotalAttendanceTime != N'نامعتبر' AND TotalAttendanceTime != N'0:00' 
                 THEN TotalAttendanceTime ELSE NULL END) AS [کمترین ساعت حضور],
        MAX(CASE WHEN TotalAttendanceTime != N'نامعتبر' AND TotalAttendanceTime != N'0:00' 
                 THEN TotalAttendanceTime ELSE NULL END) AS [بیشترین ساعت حضور],
        SUM(CASE WHEN TotalAttendanceTime = N'نامعتبر' THEN 1 ELSE 0 END) AS [تعداد رکوردهای نامعتبر],
        SUM(CASE WHEN TotalAttendanceTime = N'0:00' THEN 1 ELSE 0 END) AS [تعداد بدون حضور]
    FROM #ApprenticeTMP;

    DROP TABLE #ApprenticeTMP;
END
GO