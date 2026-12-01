# ------------------------------------------------------------------------------------
#  Окна-сообщения и вопросы Supernova: чёрный фон с анимацией «паутина», «Да» зелёная, «Нет» красная.
#  Заменяют системные MessageBox. Возвращают 'OK', 'Cancel', 'Yes' или 'No' (как MessageBox).
#  Если анимация ещё не скомпилировалась (первые секунды после запуска) - то же окно без неё.
# ------------------------------------------------------------------------------------
$script:SwDlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        SizeToContent="Height" Width="480" ShowInTaskbar="False" FontFamily="Segoe UI">
  <Window.Resources>
    <Style x:Key="SwBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="MinWidth" Value="104"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Margin" Value="10,0,0,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="7" Padding="18,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.7"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#E6EFEA"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border x:Name="Frame" Background="#030504" BorderBrush="#1E3A2A" BorderThickness="1" CornerRadius="12" Margin="12">
    <Border.Effect><DropShadowEffect BlurRadius="18" ShadowDepth="0" Opacity="0.6" Color="Black"/></Border.Effect>
    <Grid ClipToBounds="True">
      <ContentControl x:Name="Web" Opacity="0.75"/>
      <StackPanel Margin="24,18,24,20">
        <TextBlock x:Name="TbDlgTitle" Foreground="#7F9A8B" FontSize="12" Margin="0,0,0,14" TextTrimming="CharacterEllipsis"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Border x:Name="IconBd" Width="34" Height="34" CornerRadius="17" BorderThickness="1.5" VerticalAlignment="Top" Margin="0,0,14,0">
            <TextBlock x:Name="TbDlgIcon" FontSize="17" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ScrollViewer Grid.Column="1" MaxHeight="420" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <TextBlock x:Name="TbDlgText" Foreground="#E6EFEA" FontSize="14" TextWrapping="Wrap" VerticalAlignment="Center" LineHeight="20"/>
          </ScrollViewer>
        </Grid>
        <StackPanel x:Name="Buttons" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,22,0,0"/>
      </StackPanel>
    </Grid>
  </Border>
</Window>
'@

function Show-SwDialog($owner, [string]$text, [string]$title = '', [string]$buttons = 'OK', [string]$icon = 'Information') {
    if (-not $title) { $title = $script:AppTitle }
    if (-not $title) { $title = 'Supernova' }
    $w = $null; $web = $null
    try {
        $w = [Windows.Markup.XamlReader]::Parse($script:SwDlgXaml)
    } catch {
        # Запасной путь: системное окно, чтобы вопрос не потерялся.
        $r = [System.Windows.MessageBox]::Show($text, $title, $buttons, $icon)
        return [string]$r
    }
    $w.Title = $title
    $w.FindName('TbDlgTitle').Text = $title
    if ($text.Length -gt 20000) { $text = $text.Substring(0, 20000) + ' ...' }
    $w.FindName('TbDlgText').Text = $text
    switch ($icon) {
        'Question' { $g = '?'; $c = '#3DDC84' }
        'Warning'  { $g = '!'; $c = '#F5A524' }
        'Error'    { $g = [string][char]0x2716; $c = '#E5484D' }
        default    { $g = 'i'; $c = '#3DDC84' }
    }
    $bc = New-Object System.Windows.Media.BrushConverter
    $ib = $w.FindName('IconBd'); $ib.BorderBrush = $bc.ConvertFromString($c); $ib.Background = $bc.ConvertFromString('#14' + $c.Substring(1))
    $it = $w.FindName('TbDlgIcon'); $it.Text = $g; $it.Foreground = $bc.ConvertFromString($c)

    # Кнопки: положительная зелёная, отрицательная красная.
    $defs = New-Object System.Collections.ArrayList
    if ($buttons -like 'YesNo*') { [void]$defs.Add(@('Yes', 'Да', $true)); [void]$defs.Add(@('No', 'Нет', $false)) }
    elseif ($buttons -eq 'OKCancel') { [void]$defs.Add(@('OK', 'OK', $true)) }
    else { [void]$defs.Add(@('OK', 'OK', $true)) }
    if ($buttons -eq 'YesNoCancel' -or $buttons -eq 'OKCancel') { [void]$defs.Add(@('Cancel', 'Отмена', $false)) }
    $state = @{ Result = $null; Cancel = [string]$defs[$defs.Count - 1][0]; W = $w; Web = $null; First = $null }
    if ($buttons -eq 'OK' -or -not $buttons) { $state.Cancel = 'OK' }
    # Окно модальное; предыдущее состояние сохраняем на случай окна поверх окна.
    $prev = $script:SwDlg; $script:SwDlg = $state
    $panel = $w.FindName('Buttons')
    $style = $w.FindResource('SwBtn')
    foreach ($d in $defs) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $style
        $b.Content = $(if (Get-Command T -ErrorAction SilentlyContinue) { T $d[1] } else { $d[1] })
        $b.Tag = $d[0]
        if ($d[2]) { $b.Background = $bc.ConvertFromString('#1F9D55'); $b.BorderBrush = $bc.ConvertFromString('#2BB866'); $b.IsDefault = $true }
        else { $b.Background = $bc.ConvertFromString('#C0392B'); $b.BorderBrush = $bc.ConvertFromString('#D9534A') }
        if ([string]$d[0] -eq $state.Cancel) { $b.IsCancel = $true }
        $b.Add_Click({ param($s, $e) $script:SwDlg.Result = [string]$s.Tag; [System.Windows.Window]::GetWindow($s).Close() })
        [void]$panel.Children.Add($b)
        if ($null -eq $state.First) { $state.First = $b }
    }

    # Окно двигается мышью за любое место.
    $w.Add_MouseLeftButtonDown({ param($s, $e) try { $s.DragMove() } catch {} })

    # Паутина на фоне (если уже скомпилирована).
    try {
        if ($script:AnimOn -ne $false -and ('SupernovaUi.WebView' -as [type])) {
            $web = New-Object SupernovaUi.WebView
            $web.AmbientCount = 26
            $web.LinkDistance = 120
            $web.Accent = $bc.ConvertFromString('#3DDC84').Color
            $web.IsHitTestVisible = $false
            $w.FindName('Web').Content = $web
            $web.Start()
            $web.Height = [double]::NaN
            $web.Finish()
        }
    } catch { $web = $null }
    $state.Web = $web
    $w.Add_Closed({ param($s, $e) try { if ($s.Tag -and $s.Tag.Web) { $s.Tag.Web.Stop() } } catch {} })
    $w.Tag = $state
    $w.Add_ContentRendered({ param($s, $e) try { [void]$s.Tag.First.Focus() } catch {} })

    if ($null -eq $owner -and $script:Window -and $script:Window.IsVisible) { $owner = $script:Window }
    if ($owner -is [System.Windows.Window] -and $owner.IsVisible) { $w.Owner = $owner; $w.WindowStartupLocation = 'CenterOwner' }
    else { $w.WindowStartupLocation = 'CenterScreen'; $w.Topmost = $true; $w.ShowInTaskbar = $true }
    # Автотест (самопроверка): нажать кнопку сам, как пользователь.
    if ($script:DlgAutoClick) {
        $tm = New-Object System.Windows.Threading.DispatcherTimer; $tm.Interval = [TimeSpan]::FromMilliseconds(250)
        $tm.Add_Tick({ param($s, $e) $s.Stop(); $d = $script:SwDlg; if (-not $d) { return }
            if ($script:DlgAutoClick -eq 'close') { $d.W.Close(); return }
            foreach ($c in $d.W.FindName('Buttons').Children) { if ([string]$c.Tag -eq $script:DlgAutoClick) { $c.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent, $c))) } } })
        $tm.Start()
    }
    try { [void]$w.ShowDialog() } finally { $script:SwDlg = $prev }
    if ($null -eq $state.Result) { $state.Result = $state.Cancel }
    return $state.Result
}
Mark-Boot '60'
